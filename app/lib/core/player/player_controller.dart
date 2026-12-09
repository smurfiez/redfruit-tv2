// SPDX-License-Identifier: GPL-3.0-only
// The single playback contract shared by the exo and mpv backends.

import 'dart:async';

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

/// Which native playback engine is active on Android.
enum PlayerBackend { exo, mpv }

/// How the video decoder is chosen on Android.
///
/// `auto` prefers hardware and falls back to software; `hardware` and
/// `software` force one path. iOS ignores this and always uses AVPlayer.
enum DecodeMode { auto, hardware, software }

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
    this.fps = 0,
    this.decoderName,
    this.errorMessage,
  });

  final PlayerLifecycle state;
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final Size videoSize;
  final int droppedFrames;

  /// Rendered video frames per second, or 0 when not playing/unknown.
  final double fps;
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
    double? fps,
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
      fps: fps ?? this.fps,
      decoderName: decoderName ?? this.decoderName,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlayerSnapshot &&
        other.state == state &&
        other.position == position &&
        other.duration == duration &&
        other.buffered == buffered &&
        other.videoSize == videoSize &&
        other.droppedFrames == droppedFrames &&
        other.fps == fps &&
        other.decoderName == decoderName &&
        other.errorMessage == errorMessage;
  }

  @override
  int get hashCode => Object.hash(
    state,
    position,
    duration,
    buffered,
    videoSize,
    droppedFrames,
    fps,
    decoderName,
    errorMessage,
  );

  @override
  String toString() =>
      'PlayerSnapshot(${state.name}, ${position.inMilliseconds}ms/'
      '${duration.inMilliseconds}ms)';
}

/// Remote transport commands delivered from iOS Control Center, Lock Screen,
/// AirPods, or Picture-in-Picture controls.
enum PlayerRemoteCommand {
  play,
  pause,
  togglePlayPause,
  nextEpisode,
  previousEpisode,
}

/// Optional native mobile media controls (iOS AVPlayer / future Android phone).
///
/// Kept separate from [PlayerController] so TV ExoPlayer and mpv backends stay
/// untouched; tests implement this on [FakePlayerController].
abstract interface class MobileMediaCapabilities {
  bool get supportsPip;

  /// Current mute state of the shared native player.
  bool get muted;
  Stream<PlayerRemoteCommand> get remoteCommands;
  Future<void> setMuted(bool muted);
  Future<void> setAutoPip(bool enabled);
  Future<void> enterPip();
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
  });
  Future<void> clearNowPlaying();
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

  /// Reconfigures the decoder path (Android backends only; iOS is a no-op).
  Future<void> setDecodeMode(DecodeMode mode, {bool reopen = true});
  Widget buildVideoSurface(BuildContext context);
  Future<void> dispose();
}

/// [ValueNotifier] that defers [dispose] past the current frame when widgets
/// are still listening during a backend hot-swap.
class SafeValueNotifier<T> extends ValueNotifier<T> {
  SafeValueNotifier(super.value);

  /// Disposes immediately when unobserved, or post-frame once unmounting
  /// listeners have detached.
  void disposeSafely() {
    if (hasListeners) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!hasListeners) dispose();
      });
    } else {
      dispose();
    }
  }
}
