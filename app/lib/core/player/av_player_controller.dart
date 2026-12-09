// SPDX-License-Identifier: GPL-3.0-only
// AVPlayer backend over the Swift platform channels (iOS only).
//
// Commands cross `com.redfruit.tv2/av_player`, snapshots and remote transport
// commands arrive over `com.redfruit.tv2/av_player/events`, and frames render
// through the `com.redfruit.tv2/av_player_view` platform view.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'player_controller.dart';

/// [PlayerController] that drives `AVPlayerPlugin.swift`.
///
/// Unlike the Android backends this one also exposes [MobileMediaCapabilities]:
/// Picture-in-Picture, Control Center / Lock Screen commands and the Now Playing
/// card. The native side owns a single `AVPlayer`; the Flutter side only sends
/// commands and mirrors the reported snapshots.
class AvPlayerController implements PlayerController, MobileMediaCapabilities {
  AvPlayerController();

  static const String methodChannelName = 'com.redfruit.tv2/av_player';
  static const String eventChannelName = 'com.redfruit.tv2/av_player/events';
  static const String viewType = 'com.redfruit.tv2/av_player_view';

  static const MethodChannel _channel = MethodChannel(methodChannelName);
  static const EventChannel _events = EventChannel(eventChannelName);

  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();
  final StreamController<PlayerRemoteCommand> _remoteCommands =
      StreamController<PlayerRemoteCommand>.broadcast();

  StreamSubscription<Object?>? _subscription;
  PlayerSnapshot _current = const PlayerSnapshot(state: PlayerLifecycle.idle);
  bool _disposed = false;

  /// Kept locally so an [open] issued before the first surface mounts still
  /// carries the last chosen rotation/aspect/mute state.
  int _rotationDegrees = 0;
  AspectMode _aspect = AspectMode.fit;
  bool _muted = false;

  bool _iosHost() => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  @override
  PlayerSnapshot get current => _current;

  @override
  Stream<PlayerRemoteCommand> get remoteCommands => _remoteCommands.stream;

  @override
  bool get supportsPip => _iosHost();

  void _listen() {
    _subscription ??= _events.receiveBroadcastStream().listen(
      _onEvent,
      onError: (Object error) => _emit(
        _current.copyWith(state: PlayerLifecycle.error, errorMessage: '$error'),
      ),
    );
  }

  void _onEvent(Object? raw) {
    if (raw is! Map) return;
    final map = raw.cast<Object?, Object?>();
    final String? type = map['type'] as String?;
    if (type == 'remoteCommand') {
      final command = switch (map['command']) {
        'play' => PlayerRemoteCommand.play,
        'pause' => PlayerRemoteCommand.pause,
        'togglePlayPause' => PlayerRemoteCommand.togglePlayPause,
        'nextEpisode' => PlayerRemoteCommand.nextEpisode,
        'previousEpisode' => PlayerRemoteCommand.previousEpisode,
        _ => null,
      };
      if (command != null && !_remoteCommands.isClosed) {
        _remoteCommands.add(command);
      }
      return;
    }
    if (type == 'pipState') return;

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
    // A 0x0 size arrives while an item is still preparing; keep the last known
    // dimensions so the surface never collapses between episodes.
    final double width = intOf('width').toDouble();
    final double height = intOf('height').toDouble();
    final bool hasValidSize = width > 0 && height > 0;
    _emit(
      PlayerSnapshot(
        state: state,
        position: Duration(milliseconds: intOf('positionMs')),
        duration: Duration(milliseconds: intOf('durationMs')),
        buffered: Duration(milliseconds: intOf('bufferedMs')),
        videoSize: hasValidSize ? Size(width, height) : _current.videoSize,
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

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    if (_disposed) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException catch (error) {
      _emit(
        _current.copyWith(
          state: PlayerLifecycle.error,
          errorMessage: 'AVPlayer plugin unavailable: $error',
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
    await _invoke<void>('open', <String, Object?>{
      'url': url,
      'startAtMs': startAt.inMilliseconds,
      'autoPlay': autoPlay,
      'rotation': _rotationDegrees,
      'aspect': _aspect.name,
      'muted': _muted,
    });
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
      throw ArgumentError.value(
        degrees,
        'degrees',
        'must be 0, 90, 180 or 270',
      );
    }
    _rotationDegrees = degrees;
    await _invoke<void>('setRotation', <String, Object?>{'degrees': degrees});
  }

  @override
  Future<void> setAspectMode(AspectMode mode) async {
    _aspect = mode;
    await _invoke<void>('setAspect', <String, Object?>{'aspect': mode.name});
  }

  /// iOS always plays through AVPlayer; decoder selection is Android-only.
  @override
  Future<void> setDecodeMode(DecodeMode mode, {bool reopen = true}) async {}

  @override
  bool get muted => _muted;

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    await _invoke<void>('setMuted', <String, Object?>{'muted': muted});
  }

  @override
  Future<void> setAutoPip(bool enabled) =>
      _invoke<void>('setAutoPip', <String, Object?>{'enabled': enabled});

  @override
  Future<void> enterPip() async {
    await _invoke<bool>('enterPip');
  }

  @override
  Future<void> updateNowPlaying({
    required String title,
    required String subtitle,
    String? artworkLocalUrl,
    required Duration duration,
    required Duration position,
    required double rate,
    required bool playing,
    required bool hasNext,
    required bool hasPrev,
  }) {
    return _invoke<void>('updateNowPlaying', <String, Object?>{
      'title': title,
      'subtitle': subtitle,
      'artworkLocalUrl': ?artworkLocalUrl,
      'durationMs': duration.inMilliseconds,
      'positionMs': position.inMilliseconds,
      'rate': rate,
      'playing': playing,
      'hasNext': hasNext,
      'hasPrev': hasPrev,
    });
  }

  @override
  Future<void> clearNowPlaying() => _invoke<void>('clearNowPlaying');

  @override
  Widget buildVideoSurface(BuildContext context) {
    if (!_iosHost()) {
      // Widget tests and desktop hosts stay paintable without a platform view.
      return const ColoredBox(color: Color(0xFF000000));
    }
    return const IgnorePointer(
      child: ColoredBox(
        color: Color(0xFF000000),
        child: UiKitView(
          viewType: viewType,
          layoutDirection: TextDirection.ltr,
          creationParamsCodec: StandardMessageCodec(),
        ),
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
    await _remoteCommands.close();
  }
}
