// SPDX-License-Identifier: GPL-3.0-only
// Form-factor seam: one router graph chooses between the TV and phone trees.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Which product shell the app is running: 10-foot TV or handheld phone.
enum AppFormFactor { tv, mobile }

/// Optional compile-time override: `--dart-define=FORCE_FORM_FACTOR=mobile|tv`.
const String forceFormFactorEnv = String.fromEnvironment(
  'FORCE_FORM_FACTOR',
  defaultValue: '',
);

/// Resolves the [AppFormFactor] from the compile-time override, the target
/// platform and (on Android) the shortest logical side of the first view.
///
/// [platform], [views], [forceEnv] and [isWeb] are injectable so the heuristic
/// can be unit-tested without an engine view; production code calls
/// [detectFormFactor], which reads the live values.
AppFormFactor resolveFormFactor({
  TargetPlatform? platform,
  List<ui.FlutterView>? views,
  String forceEnv = forceFormFactorEnv,
  bool isWeb = kIsWeb,
}) {
  if (forceEnv == 'mobile') return AppFormFactor.mobile;
  if (forceEnv == 'tv') return AppFormFactor.tv;
  if (isWeb) return AppFormFactor.tv;
  if ((platform ?? defaultTargetPlatform) == TargetPlatform.iOS) {
    return AppFormFactor.mobile;
  }
  // Future Android phone readiness: narrow portrait/phone screens default to
  // mobile, while 10-foot Android TV (landscape >= 600dp shortestSide or the
  // 1280x720 widget-test surface) stays tv.
  if ((platform ?? defaultTargetPlatform) == TargetPlatform.android) {
    final available = views ?? ui.PlatformDispatcher.instance.views;
    if (available.isNotEmpty) {
      final view = available.first;
      final logical = view.physicalSize / view.devicePixelRatio;
      // Portrait is required as well: a 1080p TV with dpr >= 2 reports a
      // shortestSide below 600 but is always landscape, and must stay tv.
      final portrait = logical.width < logical.height;
      if (portrait && logical.shortestSide > 0 && logical.shortestSide < 600) {
        return AppFormFactor.mobile;
      }
    }
  }
  return AppFormFactor.tv;
}

/// Reads the live platform and view to pick the shell.
AppFormFactor detectFormFactor() => resolveFormFactor();

/// Every widget that needs the form factor reads this instead of [detectFormFactor]
/// so tests can pin one shell with `formFactorProvider.overrideWithValue`.
final formFactorProvider = Provider<AppFormFactor>((ref) => detectFormFactor());
