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
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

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
        val exo = ExoPlayer.Builder(ctx)
            // Audio focus: ExoPlayer pauses itself when another app takes over.
            .setAudioAttributes(audioAttributes, true)
            .setHandleAudioBecomingNoisy(true)
            .build()
        exo.addListener(playerListener)
        exo.addAnalyticsListener(analyticsListener)
        player = exo
        return exo
    }

    private fun ensureVideoSurface(exo: ExoPlayer): Long {
        val existingEntry = surfaceTextureEntry
        if (existingEntry != null) {
            if (videoSurface == null) {
                val surface = Surface(existingEntry.surfaceTexture())
                videoSurface = surface
                exo.setVideoSurface(surface)
            }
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

    private fun release() {
        handler.removeCallbacks(tick)
        hasFirstFrame = false
        player?.let { exo ->
            exo.clearVideoSurface()
            exo.removeListener(playerListener)
            exo.removeAnalyticsListener(analyticsListener)
            exo.release()
        }
        player = null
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
        map["decoder"] = exo.videoFormat?.codecs ?: exo.videoFormat?.sampleMimeType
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
        var maxHeight = 0
        val decoders = ArrayList<String>()

        val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        for (info in codecList.codecInfos) {
            if (info.isEncoder) continue
            if (isSoftwareDecoder(info)) continue
            for (mime in info.supportedTypes) {
                if (mime != "video/hevc" && mime != "video/avc") continue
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

        val abis = Build.SUPPORTED_ABIS
        return mapOf(
            "supportsHevc" to supportsHevc,
            "supportsAvc" to supportsAvc,
            "maxHeight" to minOf(maxHeight, MAX_REPORTED_HEIGHT),
            "decoders" to decoders,
            "apiLevel" to Build.VERSION.SDK_INT,
            "abi" to (if (abis.isNotEmpty()) abis[0] else ""),
            "abis" to abis.toList(),
            "playerBackend" to PLAYER_BACKEND,
        )
    }

    /** `OMX.google.*` / `c2.android.*` and `isSoftwareOnly` are never hardware. */
    private fun isSoftwareDecoder(info: MediaCodecInfo): Boolean {
        val name = info.name
        if (name.startsWith("OMX.google.") || name.startsWith("c2.android.")) {
            return true
        }
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && info.isSoftwareOnly
    }
}
