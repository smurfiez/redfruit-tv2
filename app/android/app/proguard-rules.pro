# Add project specific ProGuard rules here.

# Keep media_kit JNI entrypoints (libmpv backend).
-keep class com.alexmercerind.** { *; }

# Keep the app's own classes, including ExoPlayerPlugin.
-keep class com.redfruit.tv2.** { *; }

# Keep Media3 ExoPlayer MediaCodec internals.
-keep class androidx.media3.exoplayer.mediacodec.** { *; }
