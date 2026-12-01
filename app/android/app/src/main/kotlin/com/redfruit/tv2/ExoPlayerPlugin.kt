// SPDX-License-Identifier: GPL-3.0-only
// Media3 ExoPlayer platform channels: playback, surface discipline, codec probe.
//
// Ported from hongguoTV commit 101dc55
// (kotlin-tv/app/src/main/java/com/hongguo/tv/ui/player/ExoPlayerManager.kt and
// kotlin-tv/app/src/main/java/com/hongguo/tv/ui/player/PlayerSurfaceHost.kt):
// SurfaceView at 0°, TextureView with FIT/ZOOM/FILL matrix scaling for quarter
// turns, and one surface rebuild when crossing the 0° boundary.

package com.redfruit.tv2

import android.content.Context
import android.graphics.Color
import android.graphics.Matrix
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.SurfaceView
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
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
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * Registers the ExoPlayer method/event channels, the video platform view and the
 * hardware codec probe used by `codec_probe.dart`.
 */
class ExoPlayerPlugin : FlutterPlugin, MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        const val PLAYER_CHANNEL = "com.redfruit.tv2/exo_player"
        const val EVENTS_CHANNEL = "com.redfruit.tv2/exo_player/events"
        const val SURFACE_VIEW_TYPE = "com.redfruit.tv2/exo_surface"
        const val CODEC_PROBE_CHANNEL = "com.redfruit.tv2/codec_probe"
        const val PLAYER_BACKEND = "exo"

        private const val POSITION_INTERVAL_MS = 250L
        private const val MAX_REPORTED_HEIGHT = 1080

        /** Called from `MainActivity.configureFlutterEngine`. */
        fun register(engine: FlutterEngine) {
            engine.plugins.add(ExoPlayerPlugin())
        }
    }

    private var context: Context? = null
    private var playerChannel: MethodChannel? = null
    private var probeChannel: MethodChannel? = null
    private var eventsChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null

    private var player: ExoPlayer? = null
    private var container: FrameLayout? = null
    private var surfaceView: SurfaceView? = null
    private var textureView: TextureView? = null
    private var rotationDegrees = 0
    private var aspectMode = "fit"
    private var droppedFrames = 0L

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
            emit()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            emit()
            scheduleTicks()
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            applyAspect()
            emit()
        }

        override fun onPlayerError(error: PlaybackException) {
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

    // -------------------------------------------------------------------------
    // Lifecycle
    // -------------------------------------------------------------------------

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val messenger: BinaryMessenger = binding.binaryMessenger
        context = binding.applicationContext
        playerChannel = MethodChannel(messenger, PLAYER_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        probeChannel = MethodChannel(messenger, CODEC_PROBE_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventsChannel = EventChannel(messenger, EVENTS_CHANNEL).also {
            it.setStreamHandler(this)
        }
        binding.platformViewRegistry.registerViewFactory(
            SURFACE_VIEW_TYPE,
            SurfaceFactory(),
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        release()
        playerChannel?.setMethodCallHandler(null)
        probeChannel?.setMethodCallHandler(null)
        eventsChannel?.setStreamHandler(null)
        playerChannel = null
        probeChannel = null
        eventsChannel = null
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
                applyRotation(call.argument<Int>("degrees") ?: 0)
                result.success(null)
            }
            "setAspect" -> {
                aspectMode = call.argument<String>("aspect") ?: "fit"
                applyAspect()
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

        val exo = ensurePlayer()
        exo.setMediaItem(MediaItem.fromUri(Uri.parse(url)))
        exo.prepare()
        if (startAtMs > 0L) exo.seekTo(startAtMs)
        exo.playWhenReady = autoPlay
        rebuildVideoSurface()
        emit()
        result.success(null)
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

    /**
     * 0° keeps a SurfaceView (cheapest hardware path on Android 7 boxes);
     * quarter turns need a TextureView so the picture can be matrix-rotated.
     */
    private fun rebuildVideoSurface() {
        val exo = player ?: return
        val host = container ?: return
        val position = exo.currentPosition
        val speed = exo.playbackParameters.speed
        val playWhenReady = exo.playWhenReady

        host.removeAllViews()
        surfaceView = null
        textureView = null
        exo.clearVideoSurface()

        val params = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        if (rotationDegrees == 0) {
            val view = SurfaceView(host.context)
            view.setBackgroundColor(Color.BLACK)
            surfaceView = view
            host.addView(view, params)
            exo.setVideoSurfaceView(view)
        } else {
            val view = TextureView(host.context)
            view.isOpaque = false
            textureView = view
            host.addView(view, params)
            exo.setVideoTextureView(view)
            view.post { applyAspect() }
        }

        // Same player, same media item: only the surface was recreated.
        exo.seekTo(position)
        exo.setPlaybackSpeed(speed)
        exo.playWhenReady = playWhenReady
        applyAspect()
    }

    private fun applyRotation(degrees: Int) {
        val normalised = ((degrees % 360) + 360) % 360
        val wasQuarterTurn = rotationDegrees != 0
        val isQuarterTurn = normalised != 0
        rotationDegrees = normalised
        if (wasQuarterTurn != isQuarterTurn) {
            rebuildVideoSurface()
        } else {
            applyAspect()
        }
        emit()
    }

    /** FIT / ZOOM / FILL inside the rotated canvas, with swapped box on 90°/270°. */
    private fun applyAspect() {
        val view = textureView ?: return
        val exo = player ?: return
        val videoWidth = exo.videoSize.width
        val videoHeight = exo.videoSize.height
        val viewWidth = view.width.toFloat()
        val viewHeight = view.height.toFloat()
        if (videoWidth <= 0 || videoHeight <= 0 || viewWidth <= 0f || viewHeight <= 0f) {
            return
        }
        val quarterTurn = rotationDegrees == 90 || rotationDegrees == 270
        val boxWidth = if (quarterTurn) viewHeight else viewWidth
        val boxHeight = if (quarterTurn) viewWidth else viewHeight
        val scaleX = boxWidth / videoWidth
        val scaleY = boxHeight / videoHeight

        val matrix = Matrix()
        when (aspectMode) {
            "zoom" -> {
                val scale = maxOf(scaleX, scaleY)
                matrix.setScale(scale, scale, viewWidth / 2f, viewHeight / 2f)
            }
            "fill" -> matrix.setScale(scaleX, scaleY, viewWidth / 2f, viewHeight / 2f)
            else -> {
                val scale = minOf(scaleX, scaleY)
                matrix.setScale(scale, scale, viewWidth / 2f, viewHeight / 2f)
            }
        }
        if (rotationDegrees != 0) {
            matrix.postRotate(rotationDegrees.toFloat(), viewWidth / 2f, viewHeight / 2f)
        }
        view.setTransform(matrix)
    }

    private fun scheduleTicks() {
        handler.removeCallbacks(tick)
        if (player?.isPlaying == true) {
            handler.postDelayed(tick, POSITION_INTERVAL_MS)
        }
    }

    private fun release() {
        handler.removeCallbacks(tick)
        player?.removeListener(playerListener)
        player?.removeAnalyticsListener(analyticsListener)
        player?.release()
        player = null
        container?.removeAllViews()
        container = null
        surfaceView = null
        textureView = null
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
        map["state"] = when (exo.playbackState) {
            Player.STATE_BUFFERING -> "buffering"
            Player.STATE_READY -> if (exo.isPlaying) "playing" else "paused"
            Player.STATE_ENDED -> "completed"
            else -> "loading"
        }
        map["positionMs"] = exo.currentPosition
        map["durationMs"] = if (exo.duration == C.TIME_UNSET) 0L else exo.duration
        map["bufferedMs"] = exo.bufferedPosition
        map["width"] = exo.videoSize.width
        map["height"] = exo.videoSize.height
        map["droppedFrames"] = droppedFrames
        map["decoder"] = exo.videoFormat?.codecs ?: exo.videoFormat?.sampleMimeType
        return map
    }

    // -------------------------------------------------------------------------
    // Platform view
    // -------------------------------------------------------------------------

    private inner class ExoSurfaceView(ctx: Context) : PlatformView {
        private val host = FrameLayout(ctx).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
        }

        init {
            container = host
            ensurePlayer()
            rebuildVideoSurface()
            host.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> applyAspect() }
        }

        override fun getView(): View = host

        override fun dispose() {
            if (container === host) {
                container = null
                surfaceView = null
                textureView = null
                host.removeAllViews()
            }
        }
    }

    private inner class SurfaceFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
            ExoSurfaceView(context)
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
