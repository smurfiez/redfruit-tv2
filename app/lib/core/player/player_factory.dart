// SPDX-License-Identifier: GPL-3.0-only
// Backend selection and the process-wide player instance.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/settings_store.dart' show AppSettings, settingsProvider;
import 'av_player_controller.dart';
import 'exo_player_controller.dart';
import 'mpv_player_controller.dart';
import 'player_controller.dart';
import 'switchable_player_controller.dart';

/// `--dart-define=PLAYER_BACKEND=mpv` forces the libmpv fallback.
const String playerBackend =
    String.fromEnvironment('PLAYER_BACKEND', defaultValue: 'exo');

/// Builds one backend instance.
///
/// iOS always uses the native `AVPlayer` backend: it is the only one that can
/// drive Picture-in-Picture, the Lock Screen and Control Center. On Android
/// [backend] selects Media3 ExoPlayer or libmpv; elsewhere libmpv is the only
/// build. An explicit [backend] wins over the `PLAYER_BACKEND` dart-define.
PlayerController createPlayerController({
  PlayerBackend? backend,
  DecodeMode decodeMode = DecodeMode.auto,
}) {
  // Checked before backend validation: iOS has no libmpv build and
  // `PLAYER_BACKEND` is an Android-only switch.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return AvPlayerController();
  }
  if (backend == null && playerBackend != 'exo' && playerBackend != 'mpv') {
    throw ArgumentError.value(
      playerBackend,
      'PLAYER_BACKEND',
      'expected "exo" or "mpv"',
    );
  }
  final PlayerBackend effectiveBackend =
      backend ??
      (playerBackend == 'mpv' ? PlayerBackend.mpv : PlayerBackend.exo);
  final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  if (android && effectiveBackend == PlayerBackend.exo) {
    return ExoPlayerController(decodeMode: decodeMode);
  }
  return MpvPlayerController(decodeMode: decodeMode);
}

/// The player shared by Home preview and the fullscreen route.
///
/// Android gets a [SwitchablePlayerController]: one stable identity that
/// hot-swaps exo <-> mpv when the settings change, because every screen
/// captures this instance for its whole lifetime. iOS keeps the native
/// `AVPlayer` backend directly. Tests override this with
/// `FakePlayerController`; nothing else may construct a backend directly.
final playerControllerProvider = Provider<PlayerController>((ref) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    final controller = AvPlayerController();
    ref.onDispose(controller.dispose);
    return controller;
  }

  // Widget tests that never touch playback don't override the settings store;
  // fall back to the defaults instead of crashing the provider.
  AppSettings? initialSettings;
  var settingsAvailable = true;
  try {
    initialSettings = ref.read(settingsProvider);
  } catch (_) {
    settingsAvailable = false;
  }

  final controller = SwitchablePlayerController(
    initialBackend: initialSettings?.playerBackend ?? PlayerBackend.exo,
    initialDecodeMode: initialSettings?.decodeMode ?? DecodeMode.auto,
    factory: (PlayerBackend backend, DecodeMode decodeMode) =>
        createPlayerController(backend: backend, decodeMode: decodeMode),
  );
  if (settingsAvailable) {
    ref.listen<AppSettings>(settingsProvider, (
      AppSettings? previous,
      AppSettings next,
    ) {
      if (previous?.playerBackend == next.playerBackend &&
          previous?.decodeMode == next.decodeMode) {
        return;
      }
      unawaited(
        controller.configure(
          backend: next.playerBackend,
          decodeMode: next.decodeMode,
        ),
      );
    });
  }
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
