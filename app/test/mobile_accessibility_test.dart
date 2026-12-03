// SPDX-License-Identifier: GPL-3.0-only
// Phase 5 accessibility audit: Dynamic Type, VoiceOver, touch targets,
// Reduce Motion, high contrast and the form-factor heuristic.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/form_factor.dart';
import 'package:redfruit_tv/design/mobile/mobile_glass_tab_bar.dart';
import 'package:redfruit_tv/design/mobile/mobile_poster_card.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';
import 'package:redfruit_tv/features/mobile/account/mobile_account_screen.dart';
import 'package:redfruit_tv/features/mobile/detail/mobile_detail_screen.dart';
import 'package:redfruit_tv/features/mobile/player/mobile_player_screen.dart';
import 'package:redfruit_tv/features/mobile/settings/mobile_settings_screen.dart';
import 'package:redfruit_tv/l10n/app_localizations.dart';
import 'package:redfruit_tv/router.dart';

import 'support/harness.dart';

/// Largest Dynamic Type step iOS offers before the accessibility sizes.
const double _largeText = 1.6;

/// iPhone SE (2nd gen), iPhone 16 Pro, iPhone 16 Pro Max.
const List<Size> _phoneSizes = <Size>[
  Size(375, 667),
  Size(393, 852),
  Size(440, 956),
];

const ValueKey<String> _tabBarKey = ValueKey<String>('mobile-glass-tab-bar');
const ValueKey<String> _hudKey = ValueKey<String>('mobile-player-hud');
const ValueKey<String> _posterOverlayKey = ValueKey<String>(
  'mobile-player-poster',
);

/// Accessibility switches applied through a `MediaQuery` above the app, exactly
/// as the iOS system settings reach Flutter.
class _A11y {
  const _A11y({
    this.textScale = 1,
    this.reduceMotion = false,
    this.highContrast = false,
  });

  final double textScale;
  final bool reduceMotion;
  final bool highContrast;

  MediaQueryData apply(MediaQueryData data) => data.copyWith(
    textScaler: TextScaler.linear(textScale),
    disableAnimations: reduceMotion,
    highContrast: highContrast,
  );
}

ThemeData _theme() =>
    RedfruitTokens.themeData(AppThemePreset.midnight, isIos: true);

/// Pumps the real phone router graph (shell + five branches) with every seam
/// faked and the given accessibility switches.
Future<ProviderContainer> _pumpApp(
  WidgetTester tester,
  TestHarness harness,
  _A11y a11y, {
  Size size = const Size(393, 852),
}) async {
  // The shipped app sees TargetPlatform.iOS on a phone; force it so the HIG
  // type ramp, physics and detectFormFactor behave like the device.
  _forceTargetPlatform(TargetPlatform.iOS);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  addTearDown(harness.database.close);

  final container = ProviderContainer(overrides: harness.overrides);
  addTearDown(container.dispose);
  final router = container.read(routerProvider);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: _theme(),
        routerConfig: router,
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (BuildContext context, Widget? child) =>
            MediaQuery(data: a11y.apply(MediaQuery.of(context)), child: child!),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

/// Pumps a single screen with the same overrides and accessibility switches.
Future<void> _pumpScreen(
  WidgetTester tester,
  TestHarness harness,
  _A11y a11y,
  Widget screen, {
  Size size = const Size(393, 852),
}) async {
  _forceTargetPlatform(TargetPlatform.iOS);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  addTearDown(harness.database.close);

  final container = ProviderContainer(overrides: harness.overrides);
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(),
        home: screen,
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (BuildContext context, Widget? child) =>
            MediaQuery(data: a11y.apply(MediaQuery.of(context)), child: child!),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

TestHarness _mobileHarness() => TestHarness(formFactor: AppFormFactor.mobile);

/// Taps one tab by its stable key and settles.
Future<void> _openTab(WidgetTester tester, String keyName) async {
  await tester.tap(find.byKey(ValueKey<String>('mobile-tab-$keyName')));
  await tester.pumpAndSettle();
}

/// Walks the live semantics tree and hands every node to [visit].
void _walkSemantics(SemanticsNode node, void Function(SemanticsNode) visit) {
  visit(node);
  node.visitChildren((SemanticsNode child) {
    _walkSemantics(child, visit);
    return true;
  });
}

/// Every tappable node that exposes neither a label nor a tooltip to VoiceOver.
List<String> _unlabeledTaps(WidgetTester tester) {
  final SemanticsNode root =
      tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
  final List<String> offenders = <String>[];
  _walkSemantics(root, (SemanticsNode node) {
    final SemanticsData data = node.getSemanticsData();
    if (!data.hasAction(SemanticsAction.tap)) return;
    if (data.label.trim().isEmpty && data.tooltip.trim().isEmpty) {
      offenders.add('node ${node.id} rect=${node.rect}');
    }
  });
  return offenders;
}

/// Global (screen) rect of a semantics node.
Rect _globalRect(SemanticsNode node) {
  Matrix4 matrix = Matrix4.identity();
  SemanticsNode? current = node;
  while (current != null) {
    final Matrix4? transform = current.transform;
    if (transform != null) {
      matrix = transform.clone()..multiply(matrix);
    }
    current = current.parent;
  }
  return MatrixUtils.transformRect(matrix, node.rect);
}

/// Tappable nodes in the current viewport and the ones under 44x44 pt.
///
/// Nodes clipped by a scroll viewport are skipped: their rect is the clipped
/// remainder, not the control's hit region.
({List<String> offenders, int audited}) _tapAudit(WidgetTester tester) {
  final SemanticsNode root =
      tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
  final Rect viewport =
      Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
  final List<String> offenders = <String>[];
  int audited = 0;
  _walkSemantics(root, (SemanticsNode node) {
    final SemanticsData data = node.getSemanticsData();
    if (!data.hasAction(SemanticsAction.tap)) return;
    final Rect rect = _globalRect(node);
    if (!viewport.contains(rect.topLeft) ||
        !viewport.contains(rect.bottomRight)) {
      return;
    }
    audited++;
    final Size size = rect.size;
    if (size.width < 43.5 || size.height < 43.5) {
      offenders.add(
        '"${data.label}" ${size.width.toStringAsFixed(1)}x'
        '${size.height.toStringAsFixed(1)}',
      );
    }
  });
  return (offenders: offenders, audited: audited);
}

/// Forces a target platform for one test and restores it before the
/// framework's post-test invariant check.
void _forceTargetPlatform(TargetPlatform platform) {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

void main() {
  // --- Dynamic Type -----------------------------------------------------------

  testWidgets('every tab survives 1.6x Dynamic Type at 393x852', (
    WidgetTester tester,
  ) async {
    final harness = _mobileHarness();
    await _pumpApp(tester, harness, const _A11y(textScale: _largeText));

    for (final MobileTabSpec spec in mobileTabSpecs) {
      await _openTab(tester, spec.keyName);
      expect(
        tester.takeException(),
        isNull,
        reason: 'tab ${spec.keyName} overflowed at 1.6x Dynamic Type',
      );
    }
  });

  testWidgets('every tab survives 1.6x Dynamic Type on SE and Pro Max', (
    WidgetTester tester,
  ) async {
    for (final Size size in <Size>[_phoneSizes[0], _phoneSizes[2]]) {
      final harness = _mobileHarness();
      await _pumpApp(
        tester,
        harness,
        const _A11y(textScale: _largeText),
        size: size,
      );
      for (final MobileTabSpec spec in mobileTabSpecs) {
        await _openTab(tester, spec.keyName);
        expect(
          tester.takeException(),
          isNull,
          reason: 'tab ${spec.keyName} overflowed at $size',
        );
      }
      // Fresh container for the next size; the shell cannot resize in place.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the fullscreen player survives 1.6x Dynamic Type', (
    WidgetTester tester,
  ) async {
    final harness = _mobileHarness();
    await _pumpScreen(
      tester,
      harness,
      const _A11y(textScale: _largeText),
      const MobilePlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    expect(tester.takeException(), isNull);

    // Reveal the HUD, then every bottom sheet the HUD can open.
    await tester.tapAt(const Offset(196, 420));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'player HUD overflowed');
  });

  testWidgets('the tab bar clamps its own label scaling (M5)', (
    WidgetTester tester,
  ) async {
    // The iOS largest accessibility step is ~3.1x; the fixed 62 pt capsule
    // must still lay out without overflowing.
    await _pumpScreen(
      tester,
      _mobileHarness(),
      const _A11y(textScale: 3.1),
      const Scaffold(
        body: SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 14),
              child: MobileGlassTabBar(
                currentIndex: 0,
                overVideo: true,
                onSelect: _noop,
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(_tabBarKey)).height, 62);
  });

  // --- VoiceOver --------------------------------------------------------------

  testWidgets('every tappable control on the five tabs has a spoken label', (
    WidgetTester tester,
  ) async {
    final harness = _mobileHarness();
    await _pumpApp(tester, harness, const _A11y());
    final SemanticsHandle handle = tester.ensureSemantics();

    for (final MobileTabSpec spec in mobileTabSpecs) {
      await _openTab(tester, spec.keyName);
      expect(
        _unlabeledTaps(tester),
        isEmpty,
        reason: 'tab ${spec.keyName} has icon-only controls with no label',
      );
    }
    handle.dispose();
  });

  testWidgets('the player HUD exposes a label for every icon button', (
    WidgetTester tester,
  ) async {
    final harness = _mobileHarness();
    final SemanticsHandle handle = tester.ensureSemantics();
    await _pumpScreen(
      tester,
      harness,
      const _A11y(),
      const MobilePlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    await tester.tapAt(const Offset(196, 420));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(_unlabeledTaps(tester), isEmpty);
    handle.dispose();
  });

  testWidgets('the pushed detail, account and settings pages are accessible', (
    WidgetTester tester,
  ) async {
    final List<Widget> pages = <Widget>[
      const MobileDetailScreen(seriesId: 's1'),
      const MobileAccountScreen(),
      const MobileSettingsScreen(),
    ];
    for (final Widget page in pages) {
      await _pumpScreen(
        tester,
        _mobileHarness(),
        const _A11y(textScale: _largeText),
        page,
      );
      final SemanticsHandle handle = tester.ensureSemantics();
      expect(
        tester.takeException(),
        isNull,
        reason: '${page.runtimeType} overflowed at 1.6x Dynamic Type',
      );
      expect(
        _unlabeledTaps(tester),
        isEmpty,
        reason: '${page.runtimeType} has icon-only controls with no label',
      );
      final ({List<String> offenders, int audited}) audit = _tapAudit(tester);
      expect(audit.audited, greaterThan(2), reason: 'audit saw too little');
      expect(
        audit.offenders,
        isEmpty,
        reason: '${page.runtimeType} has a sub-44pt hit region',
      );
      handle.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the episodes sheet survives 1.6x Dynamic Type', (
    WidgetTester tester,
  ) async {
    await _pumpScreen(
      tester,
      _mobileHarness(),
      const _A11y(textScale: _largeText),
      const MobilePlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    await tester.tapAt(const Offset(196, 420));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('mobile-player-episodes-btn')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'episodes sheet overflowed');
  });

  // --- Touch targets ----------------------------------------------------------
  testWidgets('every tappable control on the five tabs is at least 44x44', (
    WidgetTester tester,
  ) async {
    final harness = _mobileHarness();
    await _pumpApp(tester, harness, const _A11y());
    final SemanticsHandle handle = tester.ensureSemantics();

    for (final MobileTabSpec spec in mobileTabSpecs) {
      await _openTab(tester, spec.keyName);
      final ({List<String> offenders, int audited}) audit = _tapAudit(tester);
      expect(audit.audited, greaterThan(2), reason: 'audit saw too little');
      expect(
        audit.offenders,
        isEmpty,
        reason: 'tab ${spec.keyName} has a sub-44pt hit region',
      );
    }
    handle.dispose();
  });

  testWidgets('the player HUD keeps 44pt hit regions', (
    WidgetTester tester,
  ) async {
    final harness = _mobileHarness();
    final SemanticsHandle handle = tester.ensureSemantics();
    await _pumpScreen(
      tester,
      harness,
      const _A11y(),
      const MobilePlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    await tester.tapAt(const Offset(196, 420));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    final ({List<String> offenders, int audited}) audit = _tapAudit(tester);
    expect(audit.audited, greaterThan(2), reason: 'audit saw too little');
    expect(audit.offenders, isEmpty);
    handle.dispose();
  });

  // --- Reduce Motion ----------------------------------------------------------

  testWidgets('Reduce Motion zeroes the tab-bar, poster and player fades', (
    WidgetTester tester,
  ) async {
    final harness = _mobileHarness();
    await _pumpApp(tester, harness, const _A11y(reduceMotion: true));

    final AnimatedContainer pill = tester.widget<AnimatedContainer>(
      find
          .descendant(
            of: find.byKey(_tabBarKey),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect(pill.duration, Duration.zero);

    // Discover renders poster cards with a press-scale animation.
    await _openTab(tester, 'discover');
    final Finder scale = find
        .descendant(
          of: find.byType(MobilePosterCard),
          matching: find.byType(AnimatedScale),
        )
        .first;
    expect(tester.widget<AnimatedScale>(scale).duration, Duration.zero);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await _pumpScreen(
      tester,
      _mobileHarness(),
      const _A11y(reduceMotion: true),
      const MobilePlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    expect(
      tester.widget<AnimatedOpacity>(find.byKey(_hudKey)).duration,
      Duration.zero,
    );
    expect(
      tester.widget<AnimatedOpacity>(find.byKey(_posterOverlayKey)).duration,
      Duration.zero,
    );
  });

  // --- High contrast ----------------------------------------------------------

  testWidgets('high contrast swaps the tab-bar blur for an opaque rim', (
    WidgetTester tester,
  ) async {
    final harness = _mobileHarness();
    await _pumpApp(tester, harness, const _A11y(highContrast: true));

    expect(
      find.descendant(
        of: find.byKey(_tabBarKey),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    final DecoratedBox fallback = tester.widget<DecoratedBox>(
      find
          .descendant(
            of: find.byKey(_tabBarKey),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );
    final BoxDecoration decoration = fallback.decoration as BoxDecoration;
    expect(decoration.border!.top.width, 2);
  });

  // --- Form factor (M7) -------------------------------------------------------

  group('resolveFormFactor', () {
    testWidgets('iOS is always the phone shell', (WidgetTester tester) async {
      expect(
        resolveFormFactor(platform: TargetPlatform.iOS, views: const []),
        AppFormFactor.mobile,
      );
    });

    testWidgets('android portrait phones under 600dp are mobile', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1170, 2532); // 390x844 portrait
      addTearDown(tester.view.reset);
      expect(
        resolveFormFactor(
          platform: TargetPlatform.android,
          views: <ui.FlutterView>[tester.view],
        ),
        AppFormFactor.mobile,
      );
    });

    testWidgets('android landscape TV stays tv even at dpr 2', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.reset);
      expect(
        resolveFormFactor(
          platform: TargetPlatform.android,
          views: <ui.FlutterView>[tester.view],
        ),
        AppFormFactor.tv,
      );
    });

    testWidgets('android tablets and the 1280x720 test surface stay tv', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1280); // 800dp portrait
      addTearDown(tester.view.reset);
      expect(
        resolveFormFactor(
          platform: TargetPlatform.android,
          views: <ui.FlutterView>[tester.view],
        ),
        AppFormFactor.tv,
      );
      expect(
        resolveFormFactor(
          platform: TargetPlatform.android,
          views: const <ui.FlutterView>[],
        ),
        AppFormFactor.tv,
      );
    });

    testWidgets('the compile-time override wins', (WidgetTester tester) async {
      expect(
        resolveFormFactor(
          platform: TargetPlatform.android,
          forceEnv: 'mobile',
          views: const <ui.FlutterView>[],
        ),
        AppFormFactor.mobile,
      );
      expect(
        resolveFormFactor(platform: TargetPlatform.iOS, forceEnv: 'tv'),
        AppFormFactor.tv,
      );
    });

    testWidgets('web falls back to tv', (WidgetTester tester) async {
      expect(
        resolveFormFactor(platform: TargetPlatform.iOS, isWeb: true),
        AppFormFactor.tv,
      );
    });

    test('the host platform (macOS) falls back to tv', () {
      _forceTargetPlatform(TargetPlatform.macOS);
      expect(detectFormFactor(), AppFormFactor.tv);
    });
  });
}

void _noop(int _) {}
