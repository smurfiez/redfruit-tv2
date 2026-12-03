// SPDX-License-Identifier: GPL-3.0-only
// Backend selection and the process-wide player instance.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'av_player_controller.dart';
import 'exo_player_controller.dart';
import 'mpv_player_controller.dart';
import 'player_controller.dart';

/// `--dart-define=PLAYER_BACKEND=mpv` forces the libmpv fallback.
const String playerBackend =
    String.fromEnvironment('PLAYER_BACKEND', defaultValue: 'exo');

/// Builds the configured backend.
///
/// iOS always uses the native `AVPlayer` backend: it is the only one that can
/// drive Picture-in-Picture, the Lock Screen and Control Center. Media3
/// ExoPlayer is the primary path shipped in the `exo` flavor; the bundled
/// libmpv backend serves the `mpv` flavor on Android.
PlayerController createPlayerController() {
  // Checked before backend validation: iOS has no libmpv build and
  // `PLAYER_BACKEND` is an Android-only switch.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return AvPlayerController();
  }
  if (playerBackend != 'exo' && playerBackend != 'mpv') {
    throw ArgumentError.value(
      playerBackend,
      'PLAYER_BACKEND',
      'expected "exo" or "mpv"',
    );
  }
  final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  if (playerBackend == 'exo' && android) return ExoPlayerController();
  return MpvPlayerController();
}

/// The player shared by Home preview and the fullscreen route.
///
/// Tests override this with `FakePlayerController`; nothing else may construct
/// a backend directly.
final playerControllerProvider = Provider<PlayerController>((ref) {
  final controller = createPlayerController();
  ref.onDispose(controller.dispose);
  return controller;
});

/// True while [playerControllerProvider] is actively advancing or loading video
/// frames, or while Home is switching between drama previews.
///
/// Used by `LiquidGlassSurface` to suspend expensive `BackdropFilter` blurs
/// during playback and carousel transitions so Skia GLES on Android TV stays smooth.
class _VideoPlayingNotifier extends Notifier<bool> {
  StreamSubscription<PlayerSnapshot>? _subscription;
  PlayerLifecycle _lifecycle = PlayerLifecycle.idle;
  bool _transitioning = false;

  @override
  bool build() {
    final player = ref.watch(playerControllerProvider);
    unawaited(_subscription?.cancel());
    _lifecycle = player.current.state;
    _subscription = player.snapshots.listen((snapshot) {
      _lifecycle = snapshot.state;
      _sync();
    });
    ref.onDispose(() => unawaited(_subscription?.cancel()));
    return _transitioning || _isPlaying(_lifecycle);
  }

  /// Keeps `BackdropFilter` suppressed across the brief pause->open gap when
  /// switching Home carousel dramas.
  void setTransitioning(bool value) {
    if (_transitioning == value) return;
    _transitioning = value;
    _sync();
  }

  void _sync() {
    final next = _transitioning || _isPlaying(_lifecycle);
    if (state != next) state = next;
  }

  static bool _isPlaying(PlayerLifecycle lifecycle) =>
      lifecycle == PlayerLifecycle.playing ||
      lifecycle == PlayerLifecycle.buffering ||
      lifecycle == PlayerLifecycle.loading;
}

final videoPlayingProvider = NotifierProvider<_VideoPlayingNotifier, bool>(
  _VideoPlayingNotifier.new,
);
