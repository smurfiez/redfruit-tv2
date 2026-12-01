// SPDX-License-Identifier: GPL-3.0-only
// Media3 ExoPlayer backend over the Kotlin platform channels.
//
// Mirrors the surface discipline of `hongguoTV` (`commit 101dc55`)
// `kotlin-tv/app/src/main/java/com/hongguo/tv/ui/player/ExoPlayerManager.kt`
// (SurfaceView at 0°, TextureView for quarter turns).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'player_controller.dart';

/// [PlayerController] that drives `ExoPlayerPlugin.kt`.
///
/// Every call crosses one of three channels:
///  * `com.redfruit.tv2/exo_player` — commands;
///  * `com.redfruit.tv2/exo_player/events` — snapshots;
///  * `com.redfruit.tv2/exo_surface` — the platform view.
class ExoPlayerController implements PlayerController {
  ExoPlayerController();

  static const String methodChannelName = 'com.redfruit.tv2/exo_player';
  static const String eventChannelName = 'com.redfruit.tv2/exo_player/events';
  static const String platformViewType = 'com.redfruit.tv2/exo_surface';

  static const MethodChannel _channel = MethodChannel(methodChannelName);
  static const EventChannel _events = EventChannel(eventChannelName);
  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();

  StreamSubscription<Object?>? _subscription;
  PlayerSnapshot _current = const PlayerSnapshot(state: PlayerLifecycle.idle);
  AspectMode _aspect = AspectMode.fit;
  int _rotationDegrees = 0;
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
    _emit(
      PlayerSnapshot(
        state: state,
        position: Duration(milliseconds: intOf('positionMs')),
        duration: Duration(milliseconds: intOf('durationMs')),
        buffered: Duration(milliseconds: intOf('bufferedMs')),
        videoSize: Size(
          intOf('width').toDouble(),
          intOf('height').toDouble(),
        ),
        droppedFrames: intOf('droppedFrames'),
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

  Future<void> _invoke(String method, [Object? arguments]) async {
    if (_disposed) return;
    try {
      await _channel.invokeMethod<void>(method, arguments);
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
    await _invoke('open', <String, Object?>{
      'url': url,
      'startAtMs': startAt.inMilliseconds,
      'autoPlay': autoPlay,
      'rotation': _rotationDegrees,
      'aspect': _aspect.name,
    });
  }

  @override
  Future<void> play() => _invoke('play');

  @override
  Future<void> pause() => _invoke('pause');

  @override
  Future<void> seek(Duration position) =>
      _invoke('seek', <String, Object?>{'positionMs': position.inMilliseconds});

  @override
  Future<void> setSpeed(double rate) =>
      _invoke('setSpeed', <String, Object?>{'speed': rate});

  @override
  Future<void> setRotationDegrees(int degrees) async {
    if (degrees != 0 && degrees != 90 && degrees != 180 && degrees != 270) {
      throw ArgumentError.value(degrees, 'degrees', 'must be 0, 90, 180 or 270');
    }
    _rotationDegrees = degrees;
    await _invoke('setRotation', <String, Object?>{'degrees': degrees});
  }

  @override
  Future<void> setAspectMode(AspectMode mode) async {
    _aspect = mode;
    await _invoke('setAspect', <String, Object?>{'aspect': mode.name});
  }

  @override
  Widget buildVideoSurface(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      // The platform view only exists on Android; keep previews paintable.
      return const ColoredBox(color: Color(0xFF000000));
    }
    return AndroidView(
      viewType: platformViewType,
      creationParams: <String, Object?>{
        'rotation': _rotationDegrees,
        'aspect': _aspect.name,
      },
      creationParamsCodec: const StandardMessageCodec(),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await _invoke('release');
    _disposed = true;
    await _subscription?.cancel();
    _subscription = null;
    await _snapshots.close();
  }
}
