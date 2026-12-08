// SPDX-License-Identifier: GPL-3.0-only
// Apple-TV calibrated design tokens for the five shipped theme presets.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// The five curated, WCAG-verified presets from the Phase 3 spec.
enum AppThemePreset { midnight, daylight, warmPaper, forest, deepSea }

/// Parses `#AARRGGBB` / `#RRGGBB` literals from the design table.
Color _hex(String value) {
  final hex = value.replaceFirst('#', '');
  final argb = hex.length == 8 ? hex : 'FF$hex';
  return Color(int.parse(argb, radix: 16));
}

/// Immutable colour tokens shared by every screen.
@immutable
class RedfruitTokens extends ThemeExtension<RedfruitTokens> {
  const RedfruitTokens({
    required this.preset,
    required this.brightness,
    required this.bgBase,
    required this.bgElevated,
    required this.bgGrouped,
    required this.labelPrimary,
    required this.labelSecondary,
    required this.labelTertiary,
    required this.accent,
    required this.accentOnFill,
    required this.focusRim,
    required this.glassFillRegular,
    required this.glassFillClear,
    required this.glassBorder,
    required this.separator,
  });

  final AppThemePreset preset;
  final Brightness brightness;
  final Color bgBase;
  final Color bgElevated;
  final Color bgGrouped;
  final Color labelPrimary;
  final Color labelSecondary;
  final Color labelTertiary;
  final Color accent;
  final Color accentOnFill;
  final Color focusRim;
  final Color glassFillRegular;
  final Color glassFillClear;
  final Color glassBorder;
  final Color separator;

  /// Fixed dark HUD palette used over video, independent of the preset.
  static const Color mediaHudFill = Color(0xB8101216);
  static const Color mediaHudLabel = Color(0xFFF5F5F7);

  /// TV reading scale.
  ///
  /// Body copy must clear ~17 sp: 13–15 sp body text is unreadable from across
  /// a room on the 720 dp test viewport. These are the only sizes body tiers
  /// may use; dense HUD chrome (timestamps, pills, keyboard keys) stays on its
  /// own smaller sizes and must not reference this scale.
  static const double tvBodyLarge = 18;
  static const double tvBodyMedium = 17;
  static const double tvBodySmall = 15;
  static const double tvLabelLarge = 17;
  static const double tvLabelMedium = 15;
  static const double tvCaption = 13;

  /// The exact token table from the Phase 3 plan.
  static RedfruitTokens ofPreset(AppThemePreset preset) {
    switch (preset) {
      case AppThemePreset.midnight:
        return const RedfruitTokens(
          preset: AppThemePreset.midnight,
          brightness: Brightness.dark,
          bgBase: Color(0xFF0B0C0F),
          bgElevated: Color(0xFF181A20),
          bgGrouped: Color(0xFF12141A),
          labelPrimary: Color(0xFFF5F5F7),
          labelSecondary: Color(0xFFA1A1A6),
          labelTertiary: Color(0xFF6E6E73),
          accent: Color(0xFFFF375F),
          accentOnFill: Color(0xFFFFFFFF),
          focusRim: Color(0xEBFFFFFF),
          glassFillRegular: Color(0xBA181A20),
          glassFillClear: Color(0x59101216),
          glassBorder: Color(0x2EFFFFFF),
          separator: Color(0x1FFFFFFF),
        );
      case AppThemePreset.daylight:
        return const RedfruitTokens(
          preset: AppThemePreset.daylight,
          brightness: Brightness.light,
          bgBase: Color(0xFFF5F5F7),
          bgElevated: Color(0xFFFFFFFF),
          bgGrouped: Color(0xFFEAEAEF),
          labelPrimary: Color(0xFF1D1D1F),
          labelSecondary: Color(0xFF515154),
          labelTertiary: Color(0xFF6E6E73),
          accent: Color(0xFFD7003A),
          accentOnFill: Color(0xFFFFFFFF),
          focusRim: Color(0xE61D1D1F),
          glassFillRegular: Color(0xCCFFFFFF),
          glassFillClear: Color(0x59101216),
          glassBorder: Color(0x24000000),
          separator: Color(0x1F000000),
        );
      case AppThemePreset.warmPaper:
        return const RedfruitTokens(
          preset: AppThemePreset.warmPaper,
          brightness: Brightness.light,
          bgBase: Color(0xFFF6F1E7),
          bgElevated: Color(0xFFFCF9F2),
          bgGrouped: Color(0xFFECE5D8),
          labelPrimary: Color(0xFF231F1A),
          labelSecondary: Color(0xFF5C5347),
          labelTertiary: Color(0xFF7A7062),
          accent: Color(0xFFB8422B),
          accentOnFill: Color(0xFFFFFFFF),
          focusRim: Color(0xE6231F1A),
          glassFillRegular: Color(0xCCF8F2E7),
          glassFillClear: Color(0x59101216),
          glassBorder: Color(0x243A2F24),
          separator: Color(0x243A2F24),
        );
      case AppThemePreset.forest:
        return const RedfruitTokens(
          preset: AppThemePreset.forest,
          brightness: Brightness.dark,
          bgBase: Color(0xFF0D1612),
          bgElevated: Color(0xFF17251F),
          bgGrouped: Color(0xFF111D18),
          labelPrimary: Color(0xFFEEF5F0),
          labelSecondary: Color(0xFF9CB2A5),
          labelTertiary: Color(0xFF6E8578),
          accent: Color(0xFF30D158),
          accentOnFill: Color(0xFF061A0C),
          focusRim: Color(0xEBEEF5F0),
          glassFillRegular: Color(0xBA17251F),
          glassFillClear: Color(0x59101216),
          glassBorder: Color(0x2EFFFFFF),
          separator: Color(0x1FFFFFFF),
        );
      case AppThemePreset.deepSea:
        return const RedfruitTokens(
          preset: AppThemePreset.deepSea,
          brightness: Brightness.dark,
          bgBase: Color(0xFF0A1320),
          bgElevated: Color(0xFF142235),
          bgGrouped: Color(0xFF0F1A2B),
          labelPrimary: Color(0xFFF0F5FA),
          labelSecondary: Color(0xFF9BB0C9),
          labelTertiary: Color(0xFF6D84A0),
          accent: Color(0xFF0A84FF),
          accentOnFill: Color(0xFFFFFFFF),
          focusRim: Color(0xEBF0F5FA),
          glassFillRegular: Color(0xBA142235),
          glassFillClear: Color(0x59101216),
          glassBorder: Color(0x2EFFFFFF),
          separator: Color(0x1FFFFFFF),
        );
    }
  }

  /// Tokens for the nearest enclosing theme, falling back to the default preset.
  static RedfruitTokens of(BuildContext context) =>
      Theme.of(context).extension<RedfruitTokens>() ??
      ofPreset(AppThemePreset.midnight);

  /// Type ramp: TV-safe by default (nothing lighter than w400 and nothing
  /// below 13 sp); mobile-calibrated when [isIos] follows Apple HIG
  /// (17 pt body default, 11 pt floor).
  static TextTheme textTheme(RedfruitTokens tokens, {bool isIos = false}) {
    TextStyle style(double size, FontWeight weight) => TextStyle(
      fontSize: size,
      fontWeight: weight,
      color: tokens.labelPrimary,
      height: 1.25,
    );
    if (isIos) {
      return TextTheme(
        displayLarge: style(44, FontWeight.w700),
        displayMedium: style(38, FontWeight.w600),
        headlineLarge: style(30, FontWeight.w600),
        headlineMedium: style(24, FontWeight.w600),
        titleLarge: style(22, FontWeight.w600),
        titleMedium: style(17, FontWeight.w500),
        bodyLarge: style(17, FontWeight.w400),
        bodyMedium: style(15, FontWeight.w400),
        bodySmall: style(13, FontWeight.w400),
        labelLarge: style(15, FontWeight.w500),
        labelMedium: style(13, FontWeight.w500),
        labelSmall: style(11, FontWeight.w500),
      );
    }
    return TextTheme(
      displayLarge: style(48, FontWeight.w700),
      displayMedium: style(40, FontWeight.w600),
      headlineLarge: style(32, FontWeight.w600),
      headlineMedium: style(26, FontWeight.w600),
      titleLarge: style(22, FontWeight.w600),
      titleMedium: style(18, FontWeight.w500),
      bodyLarge: style(tvBodyLarge, FontWeight.w400),
      bodyMedium: style(tvBodyMedium, FontWeight.w400),
      bodySmall: style(tvBodySmall, FontWeight.w400),
      labelLarge: style(tvLabelLarge, FontWeight.w500),
      labelMedium: style(tvLabelMedium, FontWeight.w500),
      labelSmall: style(tvCaption, FontWeight.w500),
    );
  }

  /// Full [ThemeData] for [preset]; every screen builds from this.
  ///
  /// [isIos] defaults to the live target platform. On iOS the platform font
  /// (SF Pro + PingFang SC) and the HIG mobile type ramp replace Roboto / the
  /// 10-foot ramp; every non-iOS build keeps the exact TV theme.
  static ThemeData themeData(AppThemePreset preset, {bool? isIos}) {
    final ios =
        isIos ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);
    final tokens = ofPreset(preset);
    final scheme = ColorScheme(
      brightness: tokens.brightness,
      primary: tokens.accent,
      onPrimary: tokens.accentOnFill,
      secondary: tokens.accent,
      onSecondary: tokens.accentOnFill,
      error: const Color(0xFFFF453A),
      onError: const Color(0xFFFFFFFF),
      surface: tokens.bgBase,
      onSurface: tokens.labelPrimary,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: tokens.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: tokens.bgBase,
      canvasColor: tokens.bgBase,
      dividerColor: tokens.separator,
      textTheme: textTheme(tokens, isIos: ios),
      // iOS resolves the system family itself (SF Pro / PingFang SC).
      fontFamily: ios ? null : 'Roboto',
      // iOS platform enables native Cupertino scroll physics and scrollbars.
      platform: ios ? TargetPlatform.iOS : null,
      splashFactory: NoSplash.splashFactory,
      visualDensity: VisualDensity.standard,
      extensions: <ThemeExtension<dynamic>>[tokens],
    );
  }

  @override
  RedfruitTokens copyWith({
    AppThemePreset? preset,
    Brightness? brightness,
    Color? bgBase,
    Color? bgElevated,
    Color? bgGrouped,
    Color? labelPrimary,
    Color? labelSecondary,
    Color? labelTertiary,
    Color? accent,
    Color? accentOnFill,
    Color? focusRim,
    Color? glassFillRegular,
    Color? glassFillClear,
    Color? glassBorder,
    Color? separator,
  }) {
    return RedfruitTokens(
      preset: preset ?? this.preset,
      brightness: brightness ?? this.brightness,
      bgBase: bgBase ?? this.bgBase,
      bgElevated: bgElevated ?? this.bgElevated,
      bgGrouped: bgGrouped ?? this.bgGrouped,
      labelPrimary: labelPrimary ?? this.labelPrimary,
      labelSecondary: labelSecondary ?? this.labelSecondary,
      labelTertiary: labelTertiary ?? this.labelTertiary,
      accent: accent ?? this.accent,
      accentOnFill: accentOnFill ?? this.accentOnFill,
      focusRim: focusRim ?? this.focusRim,
      glassFillRegular: glassFillRegular ?? this.glassFillRegular,
      glassFillClear: glassFillClear ?? this.glassFillClear,
      glassBorder: glassBorder ?? this.glassBorder,
      separator: separator ?? this.separator,
    );
  }

  @override
  RedfruitTokens lerp(RedfruitTokens? other, double t) {
    if (other == null) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t) ?? a;
    return RedfruitTokens(
      preset: t < 0.5 ? preset : other.preset,
      brightness: t < 0.5 ? brightness : other.brightness,
      bgBase: mix(bgBase, other.bgBase),
      bgElevated: mix(bgElevated, other.bgElevated),
      bgGrouped: mix(bgGrouped, other.bgGrouped),
      labelPrimary: mix(labelPrimary, other.labelPrimary),
      labelSecondary: mix(labelSecondary, other.labelSecondary),
      labelTertiary: mix(labelTertiary, other.labelTertiary),
      accent: mix(accent, other.accent),
      accentOnFill: mix(accentOnFill, other.accentOnFill),
      focusRim: mix(focusRim, other.focusRim),
      glassFillRegular: mix(glassFillRegular, other.glassFillRegular),
      glassFillClear: mix(glassFillClear, other.glassFillClear),
      glassBorder: mix(glassBorder, other.glassBorder),
      separator: mix(separator, other.separator),
    );
  }
}

/// Convenience for the few places that need a literal colour from the table.
Color redfruitHex(String value) => _hex(value);
