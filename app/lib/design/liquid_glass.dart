// SPDX-License-Identifier: GPL-3.0-only
// Three-tier glass surface: GPU-safe fallbacks for Android 7 hardware.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/player/player_factory.dart';
import '../data/settings_store.dart';
import 'theme_tokens.dart';

/// Blur budget presets. `frostedLite` keeps Mali-450 / T720 GPUs at 60 fps.
enum GlassFidelity { liquidGlass, frostedLite, highContrast }

/// `clear` is reserved for surfaces drawn over video.
enum GlassVariant { regular, clear }

/// The ONLY surface allowed to blur. Content never uses this widget.
class LiquidGlassSurface extends ConsumerWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(28)),
    this.variant = GlassVariant.regular,
    this.padding,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final GlassVariant variant;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = RedfruitTokens.of(context);
    final settings = ref.watch(settingsProvider);
    final highContrast =
        MediaQuery.highContrastOf(context) ||
        settings.glassFidelity == GlassFidelity.highContrast;

    final clear = variant == GlassVariant.clear;
    final content = Padding(padding: padding ?? EdgeInsets.zero, child: child);

    if (highContrast) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: clear ? const Color(0xFF101216) : tokens.bgElevated,
          borderRadius: borderRadius,
          border: Border.all(color: tokens.focusRim, width: 2),
        ),
        child: content,
      );
    }

    final videoPlaying = ref.watch(videoPlayingProvider);
    // Android 7 Skia/GLES needs the cheap fallback while video decodes; Apple
    // Metal on iPhone renders genuine Liquid Glass blur at 60-120 fps.
    final isIos = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    final suppressBlurForVideo =
        videoPlaying && (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS);
    if (settings.glassFidelity == GlassFidelity.frostedLite ||
        suppressBlurForVideo) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: (clear ? RedfruitTokens.mediaHudFill : tokens.glassFillRegular)
              .withValues(alpha: 0.86),
          borderRadius: borderRadius,
          border: Border.all(color: tokens.glassBorder, width: 1),
          boxShadow: const <BoxShadow>[
            BoxShadow(
              color: Color(0x33000000),
              blurRadius: 18,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: content,
      );
    }

    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(
          sigmaX: isIos ? (clear ? 14 : 22) : (clear ? 10 : 14),
          sigmaY: isIos ? (clear ? 14 : 22) : (clear ? 10 : 14),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: clear
                ? RedfruitTokens.mediaHudFill
                : tokens.glassFillRegular,
            borderRadius: borderRadius,
            border: Border.all(color: tokens.glassBorder, width: 1),
          ),
          child: content,
        ),
      ),
    );
  }
}
