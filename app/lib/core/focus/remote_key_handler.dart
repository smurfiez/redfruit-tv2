// SPDX-License-Identifier: GPL-3.0-only
// Normalises Android TV / desktop remote keys into semantic actions.

import 'package:flutter/services.dart';

/// The semantic action a remote key maps to.
enum RemoteAction { activate, back, menu, up, down, left, right }

/// Maps a raw key to a [RemoteAction], or `null` when it is not a remote key.
///
/// `backspace` is Back only outside a text field, so the search box keeps its
/// delete key.
RemoteAction? remoteActionFor(LogicalKeyboardKey key, {bool textInput = false}) {
  if (key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.gameButtonA ||
      key == LogicalKeyboardKey.space) {
    return RemoteAction.activate;
  }
  if (key == LogicalKeyboardKey.goBack ||
      key == LogicalKeyboardKey.escape ||
      key == LogicalKeyboardKey.browserBack) {
    return RemoteAction.back;
  }
  if (key == LogicalKeyboardKey.backspace && !textInput) {
    return RemoteAction.back;
  }
  if (key == LogicalKeyboardKey.contextMenu ||
      key == LogicalKeyboardKey.f2 ||
      key == LogicalKeyboardKey.info) {
    return RemoteAction.menu;
  }
  if (key == LogicalKeyboardKey.arrowUp) return RemoteAction.up;
  if (key == LogicalKeyboardKey.arrowDown) return RemoteAction.down;
  if (key == LogicalKeyboardKey.arrowLeft) return RemoteAction.left;
  if (key == LogicalKeyboardKey.arrowRight) return RemoteAction.right;
  return null;
}

/// Lets exactly one action through per physical press when a key repeats.
///
/// The player uses this so holding UP/DOWN switches one episode, not a burst.
class LongPressDebouncer {
  LongPressDebouncer({
    this.cooldown = const Duration(milliseconds: 450),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration cooldown;
  final DateTime Function() _clock;
  DateTime? _last;

  /// Returns `true` when the press should act, and starts the cooldown.
  bool tryAcquire() {
    final now = _clock();
    final last = _last;
    if (last != null && now.difference(last) < cooldown) {
      return false;
    }
    _last = now;
    return true;
  }

  /// Clears the cooldown, e.g. on key-up.
  void release() => _last = null;
}
