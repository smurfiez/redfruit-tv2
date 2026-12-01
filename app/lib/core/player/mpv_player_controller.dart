// SPDX-License-Identifier: GPL-3.0-only
// libmpv backend for the shared PlayerController contract.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'player_controller.dart';

/// Wraps `media_kit` (libmpv) in the backend-neutral playback contract.
///
/// Every Flutter-visible state change flows through [snapshots]; a missing
/// native libmpv surfaces as [PlayerLifecycle.error] instead of a silent stall.
class MpvPlayerController implements PlayerController {
  MpvPlayerController({Player? player}) : _player = player ?? Player() {
    _subscriptions = <StreamSubscription<Object?>>[
      _player.stream.playing.listen(_onPlaying),
      _player.stream.buffering.listen(_onBuffering),
      _player.stream.completed.listen(_onCompleted),
      _player.stream.position.listen(
        (position) => _emit(_current.copyWith(position: position)),
      ),
      _player.stream.duration.listen(
        (duration) => _emit(_current.copyWith(duration: duration)),
      ),
      _player.stream.buffer.listen(
        (buffered) => _emit(_current.copyWith(buffered: buffered)),
      ),
      _player.stream.width.listen((width) {
        final height = _current.videoSize.height;
        if (width != null && height > 0) {
          _emit(_current.copyWith(videoSize: Size(width.toDouble(), height)));
        }
      }),
      _player.stream.height.listen((height) {
        final width = _current.videoSize.width;
        if (height != null && width > 0) {
          _emit(_current.copyWith(videoSize: Size(width, height.toDouble())));
        }
      }),
      _player.stream.error.listen(_onError),
    ];
  }

  final Player _player;
  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();

  late final List<StreamSubscription<Object?>> _subscriptions;
  PlayerSnapshot _current = const PlayerSnapshot();
  VideoController? _video;
  AspectMode _aspect = AspectMode.fit;
  int _rotationDegrees = 0;
  bool _disposed = false;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  @override
  PlayerSnapshot get current => _current;

  void _emit(PlayerSnapshot snapshot) {
    if (_disposed) return;
    _current = snapshot;
    _snapshots.add(snapshot);
  }

  void _setState(PlayerLifecycle state) => _emit(_current.copyWith(state: state));

  void _onPlaying(bool playing) {
    if (playing) {
      _setState(PlayerLifecycle.playing);
    } else if (_current.state == PlayerLifecycle.playing ||
        _current.state == PlayerLifecycle.buffering) {
      _setState(PlayerLifecycle.paused);
    }
  }

  void _onBuffering(bool buffering) {
    if (buffering && _current.state != PlayerLifecycle.loading) {
      _setState(PlayerLifecycle.buffering);
    }
  }

  void _onCompleted(bool completed) {
    if (completed) _setState(PlayerLifecycle.completed);
  }

  void _onError(String message) {
    _emit(_current.copyWith(state: PlayerLifecycle.error, errorMessage: message));
  }

  @override
  Future<void> open(
    String url, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) async {
    _emit(
      _current.copyWith(
        state: PlayerLifecycle.loading,
        position: startAt,
        clearError: true,
      ),
    );
    try {
      await _player.open(Media(url), play: false);
      if (startAt > Duration.zero) await _player.seek(startAt);
      if (autoPlay) await _player.play();
    } catch (error) {
      _emit(
        _current.copyWith(
          state: PlayerLifecycle.error,
          errorMessage: 'libmpv could not open the stream: $error',
        ),
      );
    }
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setSpeed(double rate) => _player.setRate(rate);

  @override
  Future<void> setRotationDegrees(int degrees) async {
    if (degrees != 0 && degrees != 90 && degrees != 180 && degrees != 270) {
      throw ArgumentError.value(degrees, 'degrees', 'must be 0, 90, 180 or 270');
    }
    _rotationDegrees = degrees;
    _emit(_current);
  }

  @override
  Future<void> setAspectMode(AspectMode mode) async {
    _aspect = mode;
    _emit(_current);
  }

  @override
  Widget buildVideoSurface(BuildContext context) {
    _video ??= VideoController(_player);
    final Widget surface = Video(
      controller: _video!,
      fit: switch (_aspect) {
        AspectMode.fit => BoxFit.contain,
        AspectMode.zoom => BoxFit.cover,
        AspectMode.fill => BoxFit.fill,
      },
      controls: NoVideoControls,
    );
    if (_rotationDegrees == 0) return surface;
    return RotatedBox(quarterTurns: _rotationDegrees ~/ 90, child: surface);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _player.dispose();
    await _snapshots.close();
  }
}
