// SPDX-License-Identifier: GPL-3.0-only
// Backend selection and the process-wide player instance.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'mpv_player_controller.dart';
import 'player_controller.dart';

/// `--dart-define=PLAYER_BACKEND=mpv` forces the libmpv fallback.
const String playerBackend =
    String.fromEnvironment('PLAYER_BACKEND', defaultValue: 'exo');

/// Builds the configured backend.
///
/// The Media3 ExoPlayer backend is registered by the Android plugin in Task 14;
/// until that plugin ships, the bundled libmpv backend serves every surface so
/// Home preview is never a dead placeholder.
PlayerController createPlayerController() {
  if (playerBackend != 'exo' && playerBackend != 'mpv') {
    throw ArgumentError.value(
      playerBackend,
      'PLAYER_BACKEND',
      'expected "exo" or "mpv"',
    );
  }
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
