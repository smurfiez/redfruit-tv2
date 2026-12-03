// SPDX-License-Identifier: GPL-3.0-only
// Thin haptics facade: no-ops where the platform has no vibrator (TV, desktop).

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Haptic feedback helpers used by the mobile shell and primitives.
abstract final class AppHaptics {
  static bool get _enabled =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// Light tick for tab changes and selection.
  static void selection() {
    if (_enabled) HapticFeedback.selectionClick();
  }

  /// Light impact for taps that commit something minor.
  static void light() {
    if (_enabled) HapticFeedback.lightImpact();
  }

  /// Medium impact for state changes such as an episode swipe.
  static void medium() {
    if (_enabled) HapticFeedback.mediumImpact();
  }

  /// Heavy impact for destructive or irreversible actions.
  static void heavy() {
    if (_enabled) HapticFeedback.heavyImpact();
  }
}
