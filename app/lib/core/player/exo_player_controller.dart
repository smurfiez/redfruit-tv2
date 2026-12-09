// SPDX-License-Identifier: GPL-3.0-only
// Media3 ExoPlayer backend over the Kotlin platform channels.
//
// Renders via Flutter's TextureRegistry (GL_TEXTURE_EXTERNAL_OES) so both
// windowed and fullscreen playback composite without a VirtualDisplay copy.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'player_controller.dart';

@immutable
class _ExoSurfaceState {
  const _ExoSurfaceState({
    this.textureId,
    this.videoSize = Size.zero,
    this.pixelRatio = 1.0,
    this.rotationDegrees = 0,
    this.aspect = AspectMode.fit,
    this.hasFirstFrame = false,
  });

  final int? textureId;
  final Size videoSize;
  final double pixelRatio;
  final int rotationDegrees;
  final AspectMode aspect;

  /// The current media item has rendered at least one frame, so the reused
  /// SurfaceTexture no longer shows the previous video's last buffer.
  final bool hasFirstFrame;

  _ExoSurfaceState copyWith({
    int? textureId,
    Size? videoSize,
    double? pixelRatio,
    int? rotationDegrees,
    AspectMode? aspect,
    bool? hasFirstFrame,
  }) {
    return _ExoSurfaceState(
      textureId: textureId ?? this.textureId,
      videoSize: videoSize ?? this.videoSize,
      pixelRatio: pixelRatio ?? this.pixelRatio,
      rotationDegrees: rotationDegrees ?? this.rotationDegrees,
      aspect: aspect ?? this.aspect,
      hasFirstFrame: hasFirstFrame ?? this.hasFirstFrame,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is _ExoSurfaceState &&
        other.textureId == textureId &&
        other.videoSize == videoSize &&
        other.pixelRatio == pixelRatio &&
        other.rotationDegrees == rotationDegrees &&
        other.aspect == aspect &&
        other.hasFirstFrame == hasFirstFrame;
  }

  @override
  int get hashCode => Object.hash(
    textureId,
    videoSize,
    pixelRatio,
    rotationDegrees,
    aspect,
    hasFirstFrame,
  );
}

/// [PlayerController] that drives `ExoPlayerPlugin.kt`.
///
/// Commands cross `com.redfruit.tv2/exo_player`, snapshots arrive over
/// `com.redfruit.tv2/exo_player/events`, and video frames render via
/// Flutter's `Texture` widget backed by `TextureRegistry.SurfaceTextureEntry`.
class ExoPlayerController implements PlayerController {
  // The public parameter name `decodeMode` is part of the locked Wave 0
  // contract, so it cannot become the initializing formal `this._decodeMode`.
  ExoPlayerController({DecodeMode decodeMode = DecodeMode.auto})
      : _decodeMode = decodeMode; // ignore: prefer_initializing_formals

  static const String methodChannelName = 'com.redfruit.tv2/exo_player';
  static const String eventChannelName = 'com.redfruit.tv2/exo_player/events';

  static const MethodChannel _channel = MethodChannel(methodChannelName);
  static const EventChannel _events = EventChannel(eventChannelName);
  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();
  final SafeValueNotifier<_ExoSurfaceState> _surface =
      SafeValueNotifier<_ExoSurfaceState>(const _ExoSurfaceState());

  DecodeMode _decodeMode;
  StreamSubscription<Object?>? _subscription;
  PlayerSnapshot _current = const PlayerSnapshot(state: PlayerLifecycle.idle);
  bool _disposed = false;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  @override
  PlayerSnapshot get current => _current;

  void _listen() {
    _subscription ??= _events.receiveBroadcastStream().listen(
      _onEvent,
      onError: (Object error) => _emit(
        _current.copyWith(
          state: PlayerLifecycle.error,
          errorMessage: '$error',
        ),
      ),
    );
  }

  void _updateSurface({
    int? textureId,
    Size? videoSize,
    double? pixelRatio,
    int? rotationDegrees,
    AspectMode? aspect,
    bool? hasFirstFrame,
  }) {
    if (_disposed) return;
    _surface.value = _surface.value.copyWith(
      textureId: textureId,
      videoSize: videoSize,
      pixelRatio: pixelRatio,
      rotationDegrees: rotationDegrees,
      aspect: aspect,
      hasFirstFrame: hasFirstFrame,
    );
  }

  void _onEvent(Object? raw) {
    if (raw is! Map) return;
    final map = raw.cast<Object?, Object?>();
    int intOf(String key, [int fallback = 0]) {
      final value = map[key];
      return value is num ? value.toInt() : fallback;
    }

    final state = switch (map['state']) {
      'loading' => PlayerLifecycle.loading,
      'playing' => PlayerLifecycle.playing,
      'paused' => PlayerLifecycle.paused,
      'buffering' => PlayerLifecycle.buffering,
      'completed' => PlayerLifecycle.completed,
      'error' => PlayerLifecycle.error,
      _ => _current.state,
    };
    final videoSize = Size(
      intOf('width').toDouble(),
      intOf('height').toDouble(),
    );
    final bool hasValidSize = videoSize.width > 0 && videoSize.height > 0;
    final textureRaw = map['textureId'];
    final ratioRaw = map['pixelRatio'];
    final hasFirstFrame = map['hasFirstFrame'] is bool
        ? map['hasFirstFrame'] as bool
        : null;
    _updateSurface(
      textureId: textureRaw is num ? textureRaw.toInt() : null,
      // Preserve the last known non-zero size across STATE_BUFFERING episode
      // transitions so the outgoing SurfaceTexture frame is never stretched.
      videoSize: hasValidSize ? videoSize : null,
      pixelRatio: (ratioRaw is num && ratioRaw > 0) ? ratioRaw.toDouble() : null,
      // Backward compatibility with event streams that omit `hasFirstFrame`:
      // a playing snapshot can only exist after a first frame was rendered.
      hasFirstFrame: hasFirstFrame ?? (state == PlayerLifecycle.playing ? true : null),
    );
    _emit(
      PlayerSnapshot(
        state: state,
        position: Duration(milliseconds: intOf('positionMs')),
        duration: Duration(milliseconds: intOf('durationMs')),
        buffered: Duration(milliseconds: intOf('bufferedMs')),
        videoSize: videoSize,
        droppedFrames: intOf('droppedFrames'),
        fps: (map['fps'] as num?)?.toDouble() ?? 0,
        decoderName: map['decoder'] as String?,
        errorMessage: map['message'] as String?,
      ),
    );
  }

  void _emit(PlayerSnapshot snapshot) {
    if (_disposed) return;
    _current = snapshot;
    if (!_snapshots.isClosed) _snapshots.add(snapshot);
  }

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    if (_disposed) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException catch (error) {
      _emit(
        _current.copyWith(
          state: PlayerLifecycle.error,
          errorMessage: 'ExoPlayer plugin unavailable: $error',
        ),
      );
    } on PlatformException catch (error) {
      _emit(
        _current.copyWith(
          state: PlayerLifecycle.error,
          errorMessage: '${error.code}: ${error.message}',
        ),
      );
    }
    return null;
  }

  @override
  Future<void> open(
    String url, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) async {
    _listen();
    _emit(
      _current.copyWith(
        state: PlayerLifecycle.loading,
        position: startAt,
        clearError: true,
      ),
    );
    // Drop the stale frame synchronously, before the platform call returns:
    // the reused SurfaceTexture holds the previous video's last buffer until
    // the new one decodes, so the Texture must not paint in that window.
    _updateSurface(hasFirstFrame: false);
    final textureId = await _invoke<num>('open', <String, Object?>{
      'url': url,
      'startAtMs': startAt.inMilliseconds,
      'autoPlay': autoPlay,
      'rotation': _surface.value.rotationDegrees,
      'aspect': _surface.value.aspect.name,
      'decodeMode': _decodeMode.name,
    });
    if (textureId != null) {
      _updateSurface(textureId: textureId.toInt());
    }
  }

  @override
  Future<void> play() => _invoke<void>('play');

  @override
  Future<void> pause() => _invoke<void>('pause');

  @override
  Future<void> seek(Duration position) => _invoke<void>(
        'seek',
        <String, Object?>{'positionMs': position.inMilliseconds},
      );

  @override
  Future<void> setSpeed(double rate) =>
      _invoke<void>('setSpeed', <String, Object?>{'speed': rate});

  @override
  Future<void> setRotationDegrees(int degrees) async {
    if (degrees != 0 && degrees != 90 && degrees != 180 && degrees != 270) {
      throw ArgumentError.value(degrees, 'degrees', 'must be 0, 90, 180 or 270');
    }
    _updateSurface(rotationDegrees: degrees);
    await _invoke<void>('setRotation', <String, Object?>{'degrees': degrees});
  }

  @override
  Future<void> setAspectMode(AspectMode mode) async {
    _updateSurface(aspect: mode);
    await _invoke<void>('setAspect', <String, Object?>{'aspect': mode.name});
  }

  @override
  Future<void> setDecodeMode(DecodeMode mode, {bool reopen = true}) async {
    _decodeMode = mode;
    if (_current.isActive || _current.state == PlayerLifecycle.loading) {
      // The native side rebuilds the ExoPlayer: the reused SurfaceTexture still
      // holds the old decoder's last buffer until the new one renders.
      _updateSurface(hasFirstFrame: false);
    }
    await _invoke<void>('setDecodeMode', <String, Object?>{
      'mode': mode.name,
      'reopen': reopen,
    });
  }

  @override
  Widget buildVideoSurface(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      // The TextureRegistry surface only exists on Android; keep previews paintable.
      return const ColoredBox(color: Color(0xFF000000));
    }
    return RepaintBoundary(
      child: ValueListenableBuilder<_ExoSurfaceState>(
        valueListenable: _surface,
        builder: (BuildContext context, _ExoSurfaceState surface, _) {
          final int? id = surface.textureId;
          final bool hasSize =
              surface.videoSize.width > 0 && surface.videoSize.height > 0;
          if (id == null || !hasSize || !surface.hasFirstFrame) {
            // Opaque black until the new item renders: the reused
            // SurfaceTexture still holds the previous video's last buffer, so
            // nothing behind this surface may show through yet.
            return const ColoredBox(
              color: Color(0xFF000000),
              child: SizedBox.expand(),
            );
          }
          final double w = surface.videoSize.width * surface.pixelRatio;
          final double h = surface.videoSize.height;
          final BoxFit fit = switch (surface.aspect) {
            AspectMode.fit => BoxFit.contain,
            AspectMode.zoom => BoxFit.cover,
            AspectMode.fill => BoxFit.fill,
          };
          // Transparent outside the contained picture, so the caller decides
          // what fills the pillarbox/letterbox bars.
          return SizedBox.expand(
            child: ClipRect(
              child: FittedBox(
                fit: fit,
                child: RotatedBox(
                  quarterTurns: surface.rotationDegrees ~/ 90,
                  child: SizedBox(
                    width: w,
                    height: h,
                    child: Texture(
                      textureId: id,
                      filterQuality: FilterQuality.low,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await _invoke<void>('release');
    _disposed = true;
    await _subscription?.cancel();
    _subscription = null;
    await _snapshots.close();
    _surface.disposeSafely();
  }
}
