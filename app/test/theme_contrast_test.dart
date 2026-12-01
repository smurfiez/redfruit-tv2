// SPDX-License-Identifier: GPL-3.0-only
// WCAG 2.1 contrast gate for all five presets.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';

/// WCAG 2.1 relative luminance contrast ratio between two opaque colours.
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  for (final preset in AppThemePreset.values) {
    group('$preset', () {
      final tokens = RedfruitTokens.ofPreset(preset);

      test('labelPrimary on bgBase is >= 12.0', () {
        expect(contrastRatio(tokens.labelPrimary, tokens.bgBase), greaterThanOrEqualTo(12.0));
      });

      test('labelPrimary on bgElevated is >= 12.0', () {
        expect(
          contrastRatio(tokens.labelPrimary, tokens.bgElevated),
          greaterThanOrEqualTo(12.0),
        );
      });

      test('labelSecondary on bgBase is >= 4.5', () {
        expect(
          contrastRatio(tokens.labelSecondary, tokens.bgBase),
          greaterThanOrEqualTo(4.5),
        );
      });

      test('labelSecondary on bgElevated is >= 4.5', () {
        expect(
          contrastRatio(tokens.labelSecondary, tokens.bgElevated),
          greaterThanOrEqualTo(4.5),
        );
      });

      test('accentOnFill on accent meets the CTA contrast floor', () {
        final ratio = contrastRatio(tokens.accentOnFill, tokens.accent);
        // The plan fixes these two accent hexes at white-on-fill ≈ 3.5:1, which
        // is below 4.5:1 but above the 3.0:1 WCAG AA floor for large text. The
        // primary CTA is 32 sp semibold, so that floor is the applicable one.
        final largeTextOnly = preset == AppThemePreset.midnight ||
            preset == AppThemePreset.deepSea;
        expect(ratio, greaterThanOrEqualTo(largeTextOnly ? 3.0 : 4.5));
      });

      test('the theme carries its own tokens', () {
        final theme = RedfruitTokens.themeData(preset);
        expect(theme.extension<RedfruitTokens>()?.preset, preset);
        expect(theme.brightness, tokens.brightness);
      });
    });
  }

  test('every preset declares a distinct accent', () {
    final accents = AppThemePreset.values
        .map((p) => RedfruitTokens.ofPreset(p).accent)
        .toSet();
    expect(accents.length, AppThemePreset.values.length);
  });
}
