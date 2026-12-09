// SPDX-License-Identifier: GPL-3.0-only
// libmpv backend for the shared PlayerController contract.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'player_controller.dart';

/// Everything the [Video] surface cares about, kept separate from the
/// playback snapshot so rotation/aspect changes rebuild only the surface.
@immutable
class _MpvSurfaceState {
  const _MpvSurfaceState({
    this.rotationDegrees = 0,
    this.aspect = AspectMode.fit,
    this.hasFirstFrame = false,
  });

  final int rotationDegrees;
  final AspectMode aspect;

  /// The current media item has reported video dimensions, so the reused
  /// texture no longer shows the previous video's last buffer.
  final bool hasFirstFrame;

  _MpvSurfaceState copyWith({
    int? rotationDegrees,
    AspectMode? aspect,
    bool? hasFirstFrame,
  }) {
    return _MpvSurfaceState(
      rotationDegrees: rotationDegrees ?? this.rotationDegrees,
      aspect: aspect ?? this.aspect,
      hasFirstFrame: hasFirstFrame ?? this.hasFirstFrame,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is _MpvSurfaceState &&
        other.rotationDegrees == rotationDegrees &&
        other.aspect == aspect &&
        other.hasFirstFrame == hasFirstFrame;
  }

  @override
  int get hashCode => Object.hash(rotationDegrees, aspect, hasFirstFrame);

  @override
  String toString() =>
      '_MpvSurfaceState(rotation: $rotationDegrees, aspect: ${aspect.name}, '
      'hasFirstFrame: $hasFirstFrame)';
}

/// Wraps `media_kit` (libmpv) in the backend-neutral playback contract.
///
/// Every Flutter-visible state change flows through [snapshots]; a missing
/// native libmpv surfaces as [PlayerLifecycle.error] instead of a silent stall.
class MpvPlayerController implements PlayerController {
  MpvPlayerController({Player? player, DecodeMode decodeMode = DecodeMode.auto})
    // ignore: prefer_initializing_formals
    : _decodeMode = decodeMode {
    if (player != null) {
      _player = player;
    } else {
      // Initialization is lazy: the ExoPlayer path never pays for loading
      // libmpv at cold start.
      try {
        ensureMediaKitInitialized();
        _player = Player(
          configuration: const PlayerConfiguration(
            bufferSize: 32 * 1024 * 1024,
          ),
        );
      } catch (error) {
        _initError = 'libmpv is unavailable: $error';
      }
    }
    final created = _player;
    if (created != null) {
      _listenTo(created);
      _video = _createVideoController(created);
      _configureNative(created);
    }
  }

  static bool _mediaKitInitialized = false;

  /// Loads libmpv at most once, and only when MPV is actually used.
  static void ensureMediaKitInitialized() {
    if (_mediaKitInitialized) return;
    MediaKit.ensureInitialized();
    _mediaKitInitialized = true;
  }

  /// Maps the app-level decode mode onto libmpv's `hwdec` property.
  static String hwdecFor(DecodeMode mode) => switch (mode) {
    DecodeMode.auto => 'auto-safe',
    DecodeMode.hardware => 'mediacodec,mediacodec-copy',
    DecodeMode.software => 'no',
  };

  /// Human-readable decoder label built from mpv's `hwdec-current` and
  /// `video-codec` properties.
  @visibleForTesting
  static String decoderLabel(String hwdecCurrent, String codec) {
    final hardware = hwdecCurrent.trim();
    final name = codec.trim();
    final label = name.isEmpty ? 'unknown' : name;
    if (hardware.isNotEmpty && hardware != 'no') {
      return '$hardware ($label) (HW)';
    }
    return 'lavc ($label) (SW)';
  }

  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();
  final SafeValueNotifier<_MpvSurfaceState> _surface =
      SafeValueNotifier<_MpvSurfaceState>(const _MpvSurfaceState());
  final List<StreamSubscription<Object?>> _subscriptions =
      <StreamSubscription<Object?>>[];

  Player? _player;
  String? _initError;
  VideoController? _video;

  DecodeMode _decodeMode;
  PlayerSnapshot _current = const PlayerSnapshot();
  String? _lastUrl;
  double _speed = 1.0;

  // Width & height arrive independently; keeping them apart avoids the
  // deadlock where each listener waited for the other one.
  int _videoWidth = 0;
  int _videoHeight = 0;

  // `media_kit_video`'s Android surface listener seeks to zero when `wid`
  // attaches, which would silently reset a `startAt` open.
  Duration? _pendingStartAt;
  Duration? _startAtGuard;
  bool _startAtReSeeked = false;
  Timer? _startAtGuardTimer;

  Timer? _telemetryTimer;
  bool _telemetryBusy = false;
  bool _disposed = false;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  @override
  PlayerSnapshot get current => _current;

  @visibleForTesting
  int get debugRotationDegrees => _surface.value.rotationDegrees;

  @visibleForTesting
  AspectMode get debugAspectMode => _surface.value.aspect;

  @visibleForTesting
  bool get debugHasFirstFrame => _surface.value.hasFirstFrame;

  @visibleForTesting
  ValueListenable<Object?> get debugSurfaceListenable => _surface;

  void _listenTo(Player player) {
    _subscriptions.addAll(<StreamSubscription<Object?>>[
      player.stream.playing.listen(_onPlaying),
      player.stream.buffering.listen(_onBuffering),
      player.stream.completed.listen(_onCompleted),
      player.stream.position.listen(_onPosition),
      player.stream.duration.listen(
        (duration) => _emit(_current.copyWith(duration: duration)),
      ),
      player.stream.buffer.listen(
        (buffered) => _emit(_current.copyWith(buffered: buffered)),
      ),
      player.stream.width.listen(_onWidth),
      player.stream.height.listen(_onHeight),
      player.stream.error.listen(_onError),
    ]);
  }

  void _emit(PlayerSnapshot snapshot) {
    if (_disposed) return;
    _current = snapshot;
    _snapshots.add(snapshot);
  }

  void _setState(PlayerLifecycle state) => _emit(_current.copyWith(state: state));

  void _updateSurface({
    int? rotationDegrees,
    AspectMode? aspect,
    bool? hasFirstFrame,
  }) {
    if (_disposed) return;
    _surface.value = _surface.value.copyWith(
      rotationDegrees: rotationDegrees,
      aspect: aspect,
      hasFirstFrame: hasFirstFrame,
    );
  }

  void _onPlaying(bool playing) {
    if (playing) {
      _setState(PlayerLifecycle.playing);
      _startTelemetry();
    } else {
      _stopTelemetry();
      if (_current.state == PlayerLifecycle.playing ||
          _current.state == PlayerLifecycle.buffering) {
        _setState(PlayerLifecycle.paused);
      }
    }
  }

  void _onBuffering(bool buffering) {
    if (buffering) {
      if (_current.state != PlayerLifecycle.loading) {
        _setState(PlayerLifecycle.buffering);
        _stopTelemetry();
      }
      return;
    }
    if (_current.state == PlayerLifecycle.buffering) {
      if (_player?.state.playing == true) {
        _setState(PlayerLifecycle.playing);
        _startTelemetry();
      } else {
        _setState(PlayerLifecycle.paused);
      }
    }
  }

  void _onCompleted(bool completed) {
    if (completed) {
      _stopTelemetry();
      _setState(PlayerLifecycle.completed);
    }
  }

  void _onError(String message) {
    _stopTelemetry();
    _emit(_current.copyWith(state: PlayerLifecycle.error, errorMessage: message));
  }

  void _onPosition(Duration position) {
    _emit(_current.copyWith(position: position));
    _maybeReSeekAfterSurfaceAttach(position);
  }

  void _onWidth(int? width) {
    _videoWidth = width ?? 0;
    _emitVideoSizeIfReady();
  }

  void _onHeight(int? height) {
    _videoHeight = height ?? 0;
    _emitVideoSizeIfReady();
  }

  void _emitVideoSizeIfReady() {
    if (_videoWidth <= 0 || _videoHeight <= 0) return;
    final size = Size(_videoWidth.toDouble(), _videoHeight.toDouble());
    if (_current.videoSize != size || !_surface.value.hasFirstFrame) {
      _emit(_current.copyWith(videoSize: size));
      _updateSurface(hasFirstFrame: true);
    }
  }

  @override
  Future<void> open(
    String url, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) async {
    _lastUrl = url;
    _clearStartAtGuard();
    _pendingStartAt = startAt > Duration.zero ? startAt : null;
    _videoWidth = 0;
    _videoHeight = 0;
    _updateSurface(hasFirstFrame: false);
    _emit(
      _current.copyWith(
        state: PlayerLifecycle.loading,
        position: startAt,
        videoSize: Size.zero,
        droppedFrames: 0,
        fps: 0,
        clearError: true,
      ),
    );
    final player = _player;
    if (player == null) {
      _pendingStartAt = null;
      _emit(
        _current.copyWith(
          state: PlayerLifecycle.error,
          errorMessage: _initError,
        ),
      );
      return;
    }
    _stopTelemetry();
    try {
      await player.open(Media(url), play: false);
      await _restorePendingStartAt();
      if (_speed != 1.0) await player.setRate(_speed);
      if (autoPlay) {
        await player.play();
      } else if (!_disposed && _current.state == PlayerLifecycle.loading) {
        _setState(PlayerLifecycle.paused);
      }
    } catch (error) {
      _pendingStartAt = null;
      _emit(
        _current.copyWith(
          state: PlayerLifecycle.error,
          errorMessage: 'libmpv could not open the stream: $error',
        ),
      );
    }
  }

  /// Re-applies a `startAt` seek once libmpv knows the stream, so the
  /// Android surface attach (which seeks to zero) cannot win the race.
  Future<void> _restorePendingStartAt() async {
    final target = _pendingStartAt;
    final player = _player;
    if (target == null || player == null) return;
    if (_current.duration <= Duration.zero && _current.videoSize == Size.zero) {
      final ready = Completer<void>();
      final subscriptions = <StreamSubscription<Object?>>[
        player.stream.duration.listen((duration) {
          if (duration > Duration.zero && !ready.isCompleted) ready.complete();
        }),
        player.stream.width.listen((width) {
          if ((width ?? 0) > 0 && !ready.isCompleted) ready.complete();
        }),
        player.stream.height.listen((height) {
          if ((height ?? 0) > 0 && !ready.isCompleted) ready.complete();
        }),
      ];
      try {
        await ready.future.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        // The stream never reported metadata; seek anyway, libmpv may still
        // accept the position once it starts demuxing.
      } finally {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
      }
    }
    if (_disposed || _pendingStartAt != target) return;
    _pendingStartAt = null;
    _armStartAtGuard(target);
    await player.seek(target);
  }

  void _armStartAtGuard(Duration target) {
    // Only the real Android surface attach can reset the position; injected
    // test players never do, so they also never leave a timer behind.
    if (_player?.platform is! NativePlayer) return;
    _startAtGuard = target;
    _startAtReSeeked = false;
    _startAtGuardTimer?.cancel();
    _startAtGuardTimer = Timer(const Duration(seconds: 5), _clearStartAtGuard);
  }

  void _maybeReSeekAfterSurfaceAttach(Duration position) {
    final target = _startAtGuard;
    if (target == null) return;
    if (position >= const Duration(seconds: 1)) {
      _clearStartAtGuard();
      return;
    }
    if (_startAtReSeeked || target <= const Duration(seconds: 1)) return;
    _startAtReSeeked = true;
    final player = _player;
    if (player != null) unawaited(player.seek(target));
  }

  void _clearStartAtGuard() {
    _startAtGuardTimer?.cancel();
    _startAtGuardTimer = null;
    _startAtGuard = null;
    _startAtReSeeked = false;
  }

  @override
  Future<void> play() => _player?.play() ?? Future<void>.value();

  @override
  Future<void> pause() => _player?.pause() ?? Future<void>.value();

  @override
  Future<void> seek(Duration position) {
    _pendingStartAt = null;
    _clearStartAtGuard();
    return _player?.seek(position) ?? Future<void>.value();
  }

  @override
  Future<void> setSpeed(double rate) {
    _speed = rate;
    return _player?.setRate(rate) ?? Future<void>.value();
  }

  @override
  Future<void> setRotationDegrees(int degrees) async {
    if (degrees != 0 && degrees != 90 && degrees != 180 && degrees != 270) {
      throw ArgumentError.value(degrees, 'degrees', 'must be 0, 90, 180 or 270');
    }
    _updateSurface(rotationDegrees: degrees);
  }

  @override
  Future<void> setAspectMode(AspectMode mode) async {
    _updateSurface(aspect: mode);
  }

  @override
  Future<void> setDecodeMode(DecodeMode mode, {bool reopen = true}) async {
    if (mode == _decodeMode) return;
    _decodeMode = mode;
    final player = _player;
    if (player == null) return;
    final platform = player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('hwdec', hwdecFor(mode));
      } catch (_) {
        // The decoder is re-initialized by the re-open below anyway.
      }
    }
    if (!reopen) return;
    final url = _lastUrl;
    if (url == null) return;
    if (!_current.isActive && _current.state != PlayerLifecycle.loading) return;
    final position = _current.position;
    final wasPlaying =
        _current.state == PlayerLifecycle.playing ||
        _current.state == PlayerLifecycle.buffering;
    await open(url, startAt: position, autoPlay: wasPlaying);
  }

  VideoController? _createVideoController(Player player) {
    if (player.platform is! NativePlayer) return null;
    try {
      return VideoController(
        player,
        configuration: VideoControllerConfiguration(
          vo: 'gpu',
          hwdec: hwdecFor(_decodeMode),
          enableHardwareAcceleration: _decodeMode != DecodeMode.software,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  void _configureNative(Player player) {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    unawaited(_applyNativeProperties(platform));
  }

  Future<void> _applyNativeProperties(NativePlayer platform) async {
    const properties = <String, String>{
      'cache': 'yes',
      'demuxer-max-bytes': '33554432',
      'demuxer-max-back-bytes': '8388608',
      'vd-lavc-threads': '0',
      'vd-lavc-fast': 'yes',
    };
    for (final entry in properties.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
      } catch (_) {
        continue;
      }
    }
  }

  void _startTelemetry() {
    if (_telemetryTimer != null) return;
    final platform = _player?.platform;
    if (platform is! NativePlayer) return;
    _telemetryTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      unawaited(_pollTelemetry(platform));
    });
  }

  void _stopTelemetry() {
    _telemetryTimer?.cancel();
    _telemetryTimer = null;
  }

  Future<void> _pollTelemetry(NativePlayer platform) async {
    if (_telemetryBusy || _disposed) return;
    _telemetryBusy = true;
    try {
      final hwdec = await platform.getProperty('hwdec-current');
      final codec = await platform.getProperty('video-codec');
      final fps =
          double.tryParse(await platform.getProperty('estimated-vf-fps')) ??
          0.0;
      final dropped =
          (int.tryParse(await platform.getProperty('frame-drop-count')) ?? 0) +
          (int.tryParse(
                await platform.getProperty('decoder-frame-drop-count'),
              ) ??
              0);
      _emit(
        _current.copyWith(
          decoderName: decoderLabel(hwdec, codec),
          fps: fps,
          droppedFrames: dropped,
        ),
      );
    } catch (_) {
      return;
    } finally {
      _telemetryBusy = false;
    }
  }

  @override
  Widget buildVideoSurface(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<_MpvSurfaceState>(
        valueListenable: _surface,
        builder: (BuildContext context, _MpvSurfaceState surface, _) {
          final video = _video;
          if (!surface.hasFirstFrame || video == null) {
            // No stale buffer may flash across episode switches.
            return const ColoredBox(
              color: Color(0xFF000000),
              child: SizedBox.expand(),
            );
          }
          final Widget output = Video(
            controller: video,
            fit: switch (surface.aspect) {
              AspectMode.fit => BoxFit.contain,
              AspectMode.zoom => BoxFit.cover,
              AspectMode.fill => BoxFit.fill,
            },
            fill: const Color(0x00000000),
            filterQuality: FilterQuality.low,
            wakelock: false,
            controls: NoVideoControls,
          );
          if (surface.rotationDegrees == 0) return output;
          return RotatedBox(
            quarterTurns: surface.rotationDegrees ~/ 90,
            child: output,
          );
        },
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stopTelemetry();
    _clearStartAtGuard();
    _pendingStartAt = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _player?.dispose();
    _player = null;
    await _snapshots.close();
    _video = null;
    _surface.disposeSafely();
  }
}
