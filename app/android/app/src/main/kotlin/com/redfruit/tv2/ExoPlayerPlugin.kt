// SPDX-License-Identifier: GPL-3.0-only
// Media3 ExoPlayer platform channels: playback, TextureRegistry surface, codec probe.
//
// Renders video frames directly into Flutter's TextureRegistry (GL_TEXTURE_EXTERNAL_OES)
// so windowed and fullscreen video composite without VirtualDisplay/TextureView copies.

package com.redfruit.tv2

import android.content.Context
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo as Media3CodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File

/**
 * Registers the ExoPlayer method/event channels, the TextureRegistry surface and
 * the hardware codec probe used by `codec_probe.dart`.
 */
class ExoPlayerPlugin : FlutterPlugin, MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        const val PLAYER_CHANNEL = "com.redfruit.tv2/exo_player"
        const val EVENTS_CHANNEL = "com.redfruit.tv2/exo_player/events"
        const val CODEC_PROBE_CHANNEL = "com.redfruit.tv2/codec_probe"
        const val LOG_CHANNEL = "com.redfruit.tv2/rf_log"
        const val PLAYER_BACKEND = "exo"

        private const val POSITION_INTERVAL_MS = 250L
        private const val MAX_REPORTED_HEIGHT = 1080

        /** Called from `MainActivity.configureFlutterEngine`. */
        fun register(engine: FlutterEngine) {
            engine.plugins.add(ExoPlayerPlugin())
        }
    }

    private var context: Context? = null
    private var textureRegistry: TextureRegistry? = null
    private var playerChannel: MethodChannel? = null
    private var probeChannel: MethodChannel? = null
    private var eventsChannel: EventChannel? = null
    private var logChannelRef: MethodChannel? = null
    private var eventSink: EventChannel.EventSink? = null

    private var player: ExoPlayer? = null
    private var surfaceTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var videoSurface: Surface? = null
    private var rotationDegrees = 0
    private var aspectMode = "fit"
    private var droppedFrames = 0L

    /** Decoder selection mode: `auto`, `hardware` or `software` (DecodeMode). */
    private var decodeMode = "auto"

    /** The item currently opened, so a decode-mode switch can resume it. */
    private var currentUrl: String? = null

    /** Real MediaCodec decoder name reported for the current item. */
    private var activeDecoderName: String? = null
    private var activeDecoderIsSoftware: Boolean? = null

    /** Rendered-frame window state for the FPS readout. */
    private var fpsWindowStartMs = 0L
    private var fpsWindowFrames = 0L
    private var fps = 0.0

    /** True only after the current media item rendered its first video frame. */
    private var hasFirstFrame = false

    private val handler = Handler(Looper.getMainLooper())

    private val tick = object : Runnable {
        override fun run() {
            emit()
            if (player?.isPlaying == true) {
                handler.postDelayed(this, POSITION_INTERVAL_MS)
            }
        }
    }

    private val analyticsListener = object : AnalyticsListener {
        override fun onRenderedFirstFrame(
            eventTime: AnalyticsListener.EventTime,
            mediaFormat: Any,
            mediaStartTimeMs: Long,
        ) {
            hasFirstFrame = true
            logcat("firstFrame pos=" + player?.currentPosition)
            emit()
        }

        override fun onDroppedVideoFrames(
            eventTime: AnalyticsListener.EventTime,
            droppedFrames: Int,
            elapsedMs: Long,
        ) {
            this@ExoPlayerPlugin.droppedFrames += droppedFrames
        }

        override fun onVideoDecoderInitialized(
            eventTime: AnalyticsListener.EventTime,
            decoderName: String,
            initializedTimestampMs: Long,
            initializationDurationMs: Long,
        ) {
            activeDecoderName = decoderName
            activeDecoderIsSoftware = decodeMode == "software" || isSoftwareDecoderName(decoderName)
            logcat("videoDecoder=$decoderName sw=$activeDecoderIsSoftware decodeMode=$decodeMode")
            emit()
        }
    }

    private val playerListener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            logcat("state=" + stateName(playbackState) + " pos=" + player?.currentPosition)
            emit()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            logcat("isPlaying=" + isPlaying + " pos=" + player?.currentPosition)
            emit()
            scheduleTicks()
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            // Keep the SurfaceTexture's default buffer size in step with the
            // active stream. A reused entry keeps the previous video's buffer
            // size, so a stream with a different resolution (or a non-aligned
            // stride) is sampled against the wrong dimensions and shows a green,
            // deformed edge until the next size change.
            val entry = surfaceTextureEntry
            val width = videoSize.width
            val height = videoSize.height
            if (entry != null && width > 0 && height > 0) {
                entry.surfaceTexture().setDefaultBufferSize(width, height)
            }
            emit()
        }

        override fun onPlayerError(error: PlaybackException) {
            logcat("PLAYER_ERROR " + error.errorCodeName + ": " + (error.message ?: ""))
            val sink = eventSink ?: return
            val exo = player ?: return
            sink.success(
                snapshotMap(exo).apply {
                    put("state", "error")
                    put("message", error.errorCodeName + ": " + (error.message ?: ""))
                },
            )
        }
    }

    private fun stateName(state: Int): String = when (state) {
        Player.STATE_BUFFERING -> "buffering"
        Player.STATE_READY -> "ready"
        Player.STATE_ENDED -> "ended"
        else -> "idle"
    }

    /** Release-visible diagnostics logging (logcat tag RFPlayer). */
    private fun logcat(message: String) {
        Log.i("RFPlayer", message)
    }

    // -------------------------------------------------------------------------
    // Lifecycle
    // -------------------------------------------------------------------------

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val messenger: BinaryMessenger = binding.binaryMessenger
        context = binding.applicationContext
        textureRegistry = binding.textureRegistry
        playerChannel = MethodChannel(messenger, PLAYER_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        probeChannel = MethodChannel(messenger, CODEC_PROBE_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        val logChannel = MethodChannel(messenger, LOG_CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                if (call.method == "log") {
                    Log.i("RFLog", call.argument<String>("message") ?: "")
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
        }
        logChannelRef = logChannel
        eventsChannel = EventChannel(messenger, EVENTS_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        release()
        playerChannel?.setMethodCallHandler(null)
        probeChannel?.setMethodCallHandler(null)
        eventsChannel?.setStreamHandler(null)
        logChannelRef?.setMethodCallHandler(null)
        playerChannel = null
        probeChannel = null
        eventsChannel = null
        logChannelRef = null
        textureRegistry = null
        context = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        emit()
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    // -------------------------------------------------------------------------
    // Channels
    // -------------------------------------------------------------------------

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "probe" -> result.success(probeCodecs())
            "open" -> handleOpen(call, result)
            "play" -> {
                player?.play()
                result.success(null)
            }
            "pause" -> {
                player?.pause()
                result.success(null)
            }
            "seek" -> {
                val positionMs = call.argument<Number>("positionMs")?.toLong() ?: 0L
                player?.seekTo(positionMs)
                emit()
                result.success(null)
            }
            "setSpeed" -> {
                val speed = call.argument<Number>("speed")?.toFloat() ?: 1f
                player?.setPlaybackSpeed(speed)
                result.success(null)
            }
            "setRotation" -> {
                val degrees = call.argument<Int>("degrees") ?: 0
                rotationDegrees = ((degrees % 360) + 360) % 360
                emit()
                result.success(null)
            }
            "setAspect" -> {
                aspectMode = call.argument<String>("aspect") ?: "fit"
                emit()
                result.success(null)
            }
            "setDecodeMode" -> {
                val mode = when (call.argument<String>("mode")) {
                    "hardware" -> "hardware"
                    "software" -> "software"
                    else -> "auto"
                }
                val reopen = call.argument<Boolean>("reopen") ?: true
                if (mode == decodeMode) {
                    result.success(null)
                    return
                }
                decodeMode = mode
                logcat("setDecodeMode mode=$mode reopen=$reopen")
                val oldPlayer = player
                if (oldPlayer != null) {
                    val resumeUrl = currentUrl
                    val resumePos = oldPlayer.currentPosition.coerceAtLeast(0L)
                    val wasPlaying = oldPlayer.playWhenReady
                    val speed = oldPlayer.playbackParameters.speed
                    val hadMedia = resumeUrl != null && oldPlayer.playbackState != Player.STATE_IDLE
                    // Many Android 7 SoCs allow only ONE active hardware MediaCodec
                    // at a time: fully release the old ExoPlayer (keeping the
                    // TextureRegistry surface and event sink) before building the
                    // new one with the other renderers factory.
                    releasePlayerOnly()
                    droppedFrames = 0L
                    fpsWindowStartMs = 0L
                    fpsWindowFrames = 0L
                    fps = 0.0
                    if (reopen && hadMedia && resumeUrl != null) {
                        val exo = ensurePlayer()
                        ensureVideoSurface(exo)
                        exo.setPlaybackSpeed(speed)
                        val item = MediaItem.fromUri(Uri.parse(resumeUrl))
                        if (resumePos > 0L) {
                            exo.setMediaItem(item, resumePos)
                        } else {
                            exo.setMediaItem(item)
                        }
                        exo.prepare()
                        exo.playWhenReady = wasPlaying
                        emit()
                    }
                }
                result.success(null)
            }
            "stop" -> {
                hasFirstFrame = false
                handler.removeCallbacks(tick)
                player?.let { exo ->
                    exo.stop()
                    exo.clearMediaItems()
                }
                emit()
                result.success(null)
            }
            "release" -> {
                release()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun handleOpen(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url")
        if (url.isNullOrEmpty()) {
            result.error("invalid_url", "a local stream url is required", null)
            return
        }
        val startAtMs = call.argument<Number>("startAtMs")?.toLong() ?: 0L
        val autoPlay = call.argument<Boolean>("autoPlay") ?: true
        rotationDegrees = call.argument<Int>("rotation") ?: rotationDegrees
        aspectMode = call.argument<String>("aspect") ?: aspectMode
        // Optional per-open decode mode; switching it rebuilds only the
        // ExoPlayer instance so the old MediaCodec is freed first.
        val requestedMode = when (call.argument<String>("decodeMode")) {
            "auto" -> "auto"
            "hardware" -> "hardware"
            "software" -> "software"
            else -> null
        }
        if (requestedMode != null && requestedMode != decodeMode) {
            decodeMode = requestedMode
            releasePlayerOnly()
        }
        currentUrl = url
        activeDecoderName = null
        activeDecoderIsSoftware = null
        droppedFrames = 0L
        fpsWindowStartMs = 0L
        fpsWindowFrames = 0L
        fps = 0.0
        // The reused SurfaceTexture still holds the previous video's last frame
        // until the new media renders: report "no frame" before anything emits.
        hasFirstFrame = false
        logcat("open path=" + Uri.parse(url).path + " startAtMs=" + startAtMs + " autoPlay=" + autoPlay)

        val exo = ensurePlayer()
        val textureId = ensureVideoSurface(exo)
        if (exo.playbackState != Player.STATE_IDLE) {
            exo.stop()
            exo.clearMediaItems()
        }
        val item = MediaItem.fromUri(Uri.parse(url))
        if (startAtMs > 0L) {
            exo.setMediaItem(item, startAtMs)
        } else {
            exo.setMediaItem(item)
        }
        exo.prepare()
        exo.playWhenReady = autoPlay
        emit()
        result.success(textureId)
    }

    // -------------------------------------------------------------------------
    // Player and surfaces
    // -------------------------------------------------------------------------

    private fun ensurePlayer(): ExoPlayer {
        player?.let { return it }
        val ctx = context
            ?: throw IllegalStateException("ExoPlayerPlugin is not attached")
        val audioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()
        val renderersFactory = buildRenderersFactory(ctx, decodeMode)
        val exo = ExoPlayer.Builder(ctx, renderersFactory)
            // Audio focus: ExoPlayer pauses itself when another app takes over.
            .setAudioAttributes(audioAttributes, true)
            .setHandleAudioBecomingNoisy(true)
            .build()
        exo.addListener(playerListener)
        exo.addAnalyticsListener(analyticsListener)
        player = exo
        return exo
    }

    /**
     * Renderers factory for the DecodeMode matrix. `auto` keeps ExoPlayer's
     * default selector (hardware first) with decoder fallback enabled;
     * `hardware`/`software` force one path with fallback disabled. Non-video
     * MIME types (audio, subtitles) always pass through untouched.
     */
    private fun buildRenderersFactory(ctx: Context, mode: String): DefaultRenderersFactory {
        val selector = MediaCodecSelector { mimeType, requiresSecureDecoder, requiresTunnelingDecoder ->
            val all = MediaCodecSelector.DEFAULT.getDecoderInfos(
                mimeType,
                requiresSecureDecoder,
                requiresTunnelingDecoder,
            )
            if (!MimeTypes.isVideo(mimeType)) {
                all
            } else {
                when (mode) {
                    "hardware" -> all.filter { !isSoftwareMedia3Codec(it) }
                    "software" -> all.filter { isSoftwareMedia3Codec(it) }
                    else -> all
                }
            }
        }
        return DefaultRenderersFactory(ctx)
            .setEnableDecoderFallback(mode == "auto")
            .setMediaCodecSelector(selector)
    }

    private fun ensureVideoSurface(exo: ExoPlayer): Long {
        val existingEntry = surfaceTextureEntry
        if (existingEntry != null) {
            // The entry survives decode-mode switches, but a freshly built
            // ExoPlayer starts with no video surface: always (re)bind it.
            val surface = videoSurface ?: Surface(existingEntry.surfaceTexture()).also {
                videoSurface = it
            }
            exo.setVideoSurface(surface)
            return existingEntry.id()
        }
        val registry = textureRegistry
            ?: throw IllegalStateException("ExoPlayerPlugin is not attached")
        val entry = registry.createSurfaceTexture()
        val surface = Surface(entry.surfaceTexture())
        surfaceTextureEntry = entry
        videoSurface = surface
        exo.setVideoSurface(surface)
        return entry.id()
    }

    private fun scheduleTicks() {
        handler.removeCallbacks(tick)
        if (player?.isPlaying == true) {
            handler.postDelayed(tick, POSITION_INTERVAL_MS)
        }
    }

    /**
     * Tears down only the [ExoPlayer] instance. The surface texture entry,
     * [videoSurface] and [eventSink] stay alive so a decode-mode switch can
     * rebuild the player without flickering the Texture widget.
     */
    private fun releasePlayerOnly() {
        handler.removeCallbacks(tick)
        hasFirstFrame = false
        activeDecoderName = null
        activeDecoderIsSoftware = null
        player?.let { exo ->
            exo.clearVideoSurface()
            exo.removeListener(playerListener)
            exo.removeAnalyticsListener(analyticsListener)
            exo.release()
        }
        player = null
    }

    private fun release() {
        releasePlayerOnly()
        currentUrl = null
        videoSurface?.release()
        videoSurface = null
        surfaceTextureEntry?.release()
        surfaceTextureEntry = null
        eventSink = null
    }

    // -------------------------------------------------------------------------
    // Snapshots
    // -------------------------------------------------------------------------

    private fun emit() {
        val sink = eventSink ?: return
        val exo = player ?: return
        sink.success(snapshotMap(exo))
    }

    private fun snapshotMap(exo: ExoPlayer): HashMap<String, Any?> {
        val map = HashMap<String, Any?>()
        val size = exo.videoSize
        val pixelRatio = if (size.pixelWidthHeightRatio > 0f) size.pixelWidthHeightRatio else 1f
        map["state"] = when (exo.playbackState) {
            Player.STATE_BUFFERING -> "buffering"
            Player.STATE_READY -> if (exo.isPlaying) "playing" else "paused"
            Player.STATE_ENDED -> "completed"
            else -> "loading"
        }
        map["positionMs"] = exo.currentPosition
        map["durationMs"] = if (exo.duration == C.TIME_UNSET) 0L else exo.duration
        map["bufferedMs"] = exo.bufferedPosition
        map["width"] = size.width
        map["height"] = size.height
        map["pixelRatio"] = pixelRatio.toDouble()
        map["textureId"] = surfaceTextureEntry?.id()
        map["hasFirstFrame"] = hasFirstFrame
        map["droppedFrames"] = droppedFrames
        map["fps"] = currentFps(exo)
        // The real MediaCodec decoder (from onVideoDecoderInitialized), tagged
        // HW/SW, instead of the container codec string (e.g. `hvc1`).
        map["decoder"] = activeDecoderName?.let { name ->
            val sw = activeDecoderIsSoftware == true
            "$name (${if (sw) "SW" else "HW"})"
        } ?: exo.videoFormat?.codecs ?: exo.videoFormat?.sampleMimeType
        return map
    }

    /**
     * Rendered frames per second over a rolling ~500 ms window, derived from the
     * decoder's cumulative rendered-buffer counter. Returns 0 until enough frames
     * have elapsed to measure, and while paused/idle.
     */
    private fun currentFps(exo: ExoPlayer): Double {
        val rendered = (exo.videoDecoderCounters?.renderedOutputBufferCount ?: 0).toLong()
        val now = SystemClock.elapsedRealtime()
        if (fpsWindowStartMs == 0L) {
            fpsWindowStartMs = now
            fpsWindowFrames = rendered
            return 0.0
        }
        // The decoder counter resets when a new stream is opened; restart the
        // window instead of reporting a negative rate.
        if (rendered < fpsWindowFrames) {
            fpsWindowFrames = rendered
            fpsWindowStartMs = now
            fps = 0.0
            return 0.0
        }
        val elapsed = now - fpsWindowStartMs
        if (elapsed < 500L) return fps
        fps = ((rendered - fpsWindowFrames) * 1000.0 / elapsed).coerceAtLeast(0.0)
        fpsWindowFrames = rendered
        fpsWindowStartMs = now
        return fps
    }

    // -------------------------------------------------------------------------
    // Hardware codec probe
    // -------------------------------------------------------------------------

    private fun probeCodecs(): Map<String, Any> {
        var supportsHevc = false
        var supportsAvc = false
        var supportsSwHevc = false
        var maxHeight = 0
        val decoders = ArrayList<String>()

        val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        for (info in codecList.codecInfos) {
            if (info.isEncoder) continue
            val software = isSoftwareDecoder(info)
            for (mime in info.supportedTypes) {
                if (mime != "video/hevc" && mime != "video/avc") continue
                if (software) {
                    // `effectiveSupportsHevc` needs to know whether software
                    // mode can still decode HEVC on this device.
                    if (mime == "video/hevc") supportsSwHevc = true
                    continue
                }
                decoders.add(info.name + " (" + mime + ")")
                if (mime == "video/hevc") supportsHevc = true
                if (mime == "video/avc") supportsAvc = true
                val height = info.getCapabilitiesForType(mime)
                    .videoCapabilities
                    .supportedHeights
                    .upper
                if (height > maxHeight) maxHeight = height
            }
        }

        val mpvAvailable = context?.applicationInfo?.nativeLibraryDir?.let { dir ->
            File(dir, "libmpv.so").exists()
        } ?: false

        val abis = Build.SUPPORTED_ABIS
        return mapOf(
            "supportsHevc" to supportsHevc,
            "supportsAvc" to supportsAvc,
            "supportsSwHevc" to supportsSwHevc,
            "mpvAvailable" to mpvAvailable,
            "maxHeight" to minOf(maxHeight, MAX_REPORTED_HEIGHT),
            "decoders" to decoders,
            "apiLevel" to Build.VERSION.SDK_INT,
            "abi" to (if (abis.isNotEmpty()) abis[0] else ""),
            "abis" to abis.toList(),
            "playerBackend" to PLAYER_BACKEND,
        )
    }

    /** `OMX.google.*`, `c2.android.*` and vendor `.sw.` decoders are software. */
    private fun isSoftwareDecoderName(name: String): Boolean {
        return name.startsWith("OMX.google.") ||
            name.startsWith("c2.android.") ||
            name.contains(".sw.", ignoreCase = true)
    }

    /** `OMX.google.*` / `c2.android.*` and `isSoftwareOnly` are never hardware. */
    private fun isSoftwareDecoder(info: MediaCodecInfo): Boolean {
        if (isSoftwareDecoderName(info.name)) return true
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && info.isSoftwareOnly
    }

    /** Media3's own software-only flag or a known software decoder name. */
    private fun isSoftwareMedia3Codec(info: Media3CodecInfo): Boolean {
        return info.softwareOnly || isSoftwareDecoderName(info.name)
    }
}
