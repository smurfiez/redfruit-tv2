// SPDX-License-Identifier: GPL-3.0-only
// The single playback contract shared by the exo and mpv backends.

import 'package:flutter/widgets.dart';

/// Playback lifecycle shared by every backend.
enum PlayerLifecycle {
  idle,
  loading,
  playing,
  paused,
  buffering,
  completed,
  error,
}

/// Picture fitting modes, mirrored by the settings store.
enum AspectMode { fit, zoom, fill }

/// One immutable playback snapshot.
@immutable
class PlayerSnapshot {
  const PlayerSnapshot({
    this.state = PlayerLifecycle.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffered = Duration.zero,
    this.videoSize = Size.zero,
    this.droppedFrames = 0,
    this.decoderName,
    this.errorMessage,
  });

  final PlayerLifecycle state;
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final Size videoSize;
  final int droppedFrames;
  final String? decoderName;
  final String? errorMessage;

  bool get isActive =>
      state == PlayerLifecycle.playing ||
      state == PlayerLifecycle.paused ||
      state == PlayerLifecycle.buffering;

  PlayerSnapshot copyWith({
    PlayerLifecycle? state,
    Duration? position,
    Duration? duration,
    Duration? buffered,
    Size? videoSize,
    int? droppedFrames,
    String? decoderName,
    String? errorMessage,
    bool clearError = false,
  }) {
    return PlayerSnapshot(
      state: state ?? this.state,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      buffered: buffered ?? this.buffered,
      videoSize: videoSize ?? this.videoSize,
      droppedFrames: droppedFrames ?? this.droppedFrames,
      decoderName: decoderName ?? this.decoderName,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }

  @override
  String toString() =>
      'PlayerSnapshot(${state.name}, ${position.inMilliseconds}ms/'
      '${duration.inMilliseconds}ms)';
}

/// The only playback surface the UI knows about.
///
/// Home previews, the fullscreen player and the tests all speak this contract;
/// swapping between Media3 ExoPlayer and libmpv never touches feature code.
abstract class PlayerController {
  Stream<PlayerSnapshot> get snapshots;
  PlayerSnapshot get current;
  Future<void> open(
    String url, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  });
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double rate);

  /// `0`, `90`, `180` or `270`.
  Future<void> setRotationDegrees(int degrees);
  Future<void> setAspectMode(AspectMode mode);
  Widget buildVideoSurface(BuildContext context);
  Future<void> dispose();
}
