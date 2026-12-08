// SPDX-License-Identifier: GPL-3.0-only
// Phone shell tests: tab bar chrome, branch switching, state preservation.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/core/form_factor.dart';
import 'package:redfruit_tv/design/liquid_glass.dart';
import 'package:redfruit_tv/design/mobile/mobile_bottom_sheet.dart';
import 'package:redfruit_tv/design/mobile/mobile_glass_tab_bar.dart';
import 'package:redfruit_tv/design/mobile/mobile_poster_card.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';
import 'package:redfruit_tv/features/mobile/discover/mobile_discover_screen.dart';
import 'package:redfruit_tv/features/mobile/home/mobile_home_screen.dart';
import 'package:redfruit_tv/features/mobile/library/mobile_library_screen.dart';
import 'package:redfruit_tv/features/mobile/mobile_app_shell.dart';
import 'package:redfruit_tv/features/mobile/ranking/mobile_ranking_screen.dart';
import 'package:redfruit_tv/features/mobile/search/mobile_search_screen.dart';
import 'package:redfruit_tv/l10n/app_localizations.dart';
import 'package:redfruit_tv/router.dart';

import 'support/harness.dart';

/// Pumps the real mobile router graph on an iPhone 16 Pro surface with every
/// seam faked by [harness].
Future<ProviderContainer> _pumpMobileApp(
  WidgetTester tester,
  TestHarness harness,
) async {
  tester.view.physicalSize = const Size(393, 852);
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
        theme: RedfruitTokens.themeData(AppThemePreset.midnight, isIos: true),
        routerConfig: router,
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

MobileGlassTabBar _tabBar(WidgetTester tester) =>
    tester.widget<MobileGlassTabBar>(find.byType(MobileGlassTabBar));

LiquidGlassSurface _tabBarSurface(WidgetTester tester) =>
    tester.widget<LiquidGlassSurface>(
      find.byKey(const ValueKey<String>('mobile-glass-tab-bar')),
    );

/// Hosts a button that opens [showMobileSheet] like a screen would.
class _SheetHost extends StatelessWidget {
  const _SheetHost();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => showMobileSheet<void>(
              context: context,
              title: 'Episodes',
              builder: (BuildContext context, ScrollController controller) =>
                  ListView.builder(
                    controller: controller,
                    itemCount: 20,
                    itemBuilder: (BuildContext context, int index) =>
                        ListTile(title: Text('Row $index')),
                  ),
            ),
            child: const Text('open-sheet'),
          ),
        ),
      ),
    );
  }
}

void main() {
  test('TV theme keeps Roboto and the 10-foot type ramp', () {
    final theme = RedfruitTokens.themeData(
      AppThemePreset.midnight,
      isIos: false,
    );
    expect(theme.textTheme.bodyLarge?.fontSize, RedfruitTokens.tvBodyLarge);
    expect(
      theme.textTheme.bodyMedium?.fontSize,
      RedfruitTokens.tvBodyMedium,
    );
    expect(theme.textTheme.bodySmall?.fontSize, RedfruitTokens.tvBodySmall);
    expect(theme.textTheme.labelLarge?.fontSize, RedfruitTokens.tvLabelLarge);
    expect(
      theme.textTheme.labelMedium?.fontSize,
      RedfruitTokens.tvLabelMedium,
    );
    expect(theme.textTheme.labelSmall?.fontSize, RedfruitTokens.tvCaption);
    expect(theme.textTheme.bodySmall?.fontWeight, FontWeight.w400);
  });

  test('iOS theme switches to the HIG ramp and the platform font', () {
    final theme = RedfruitTokens.themeData(
      AppThemePreset.midnight,
      isIos: true,
    );
    expect(theme.textTheme.bodyLarge?.fontSize, 17);
    expect(theme.textTheme.bodyMedium?.fontSize, 15);
    expect(theme.textTheme.bodySmall?.fontSize, 13);
    expect(theme.textTheme.labelSmall?.fontSize, 11);
    expect(theme.textTheme.labelSmall?.fontWeight, FontWeight.w500);
  });

  testWidgets('TestHarness defaults to the TV form factor', (tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const SizedBox.shrink());

    expect(harness.formFactor, AppFormFactor.tv);
    expect(harness.container.read(formFactorProvider), AppFormFactor.tv);
  });

  testWidgets('mobile shell renders all five tabs over the home branch', (
    tester,
  ) async {
    final harness = TestHarness(formFactor: AppFormFactor.mobile);
    await _pumpMobileApp(tester, harness);

    // Branch 0 is the initial location and is the only branch on stage.
    expect(find.byType(MobileHomeScreen), findsOneWidget);
    expect(find.byType(MobileGlassTabBar), findsOneWidget);

    for (final MobileTabSpec spec in mobileTabSpecs) {
      expect(
        find.byKey(ValueKey<String>('mobile-tab-${spec.keyName}')),
        findsOneWidget,
        reason: 'tab ${spec.keyName} must be tappable',
      );
    }
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Discover'), findsOneWidget);
    expect(find.text('Rankings'), findsOneWidget);
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('Search'), findsOneWidget);

    // HIG minimum hit region: every tab cell is at least 44x44.
    final tabSize = tester.getSize(
      find.byKey(const ValueKey<String>('mobile-tab-home')),
    );
    expect(tabSize.height, greaterThanOrEqualTo(44));
    expect(tabSize.width, greaterThanOrEqualTo(44));

    final bar = _tabBar(tester);
    expect(bar.currentIndex, 0);
    expect(bar.overVideo, isTrue, reason: 'Home is the reels branch');
    expect(_tabBarSurface(tester).variant, GlassVariant.clear);

    // The immersive scope is live for the Home screen.
    final scope = tester.widget<MobileActiveBranchScope>(
      find.byType(MobileActiveBranchScope),
    );
    expect(scope.homeActive, isTrue);
  });

  testWidgets('tab switching preserves branch state and updates overVideo', (
    tester,
  ) async {
    final harness = TestHarness(formFactor: AppFormFactor.mobile);
    await _pumpMobileApp(tester, harness);

    final homeElement = tester.element(find.byType(MobileHomeScreen));

    await tester.tap(find.byKey(const ValueKey<String>('mobile-tab-discover')));
    await tester.pumpAndSettle();

    expect(find.byType(MobileDiscoverScreen), findsOneWidget);
    final discoverBar = _tabBar(tester);
    expect(discoverBar.currentIndex, 1);
    expect(discoverBar.overVideo, isFalse);
    expect(_tabBarSurface(tester).variant, GlassVariant.regular);
    expect(
      tester
          .widget<MobileActiveBranchScope>(find.byType(MobileActiveBranchScope))
          .homeActive,
      isFalse,
    );

    // IndexedStack keeps the Home branch mounted (offstage) while discover is
    // on stage, so its state survives the switch.
    expect(find.byType(MobileHomeScreen, skipOffstage: false), findsOneWidget);

    // Every remaining tab resolves to its own branch.
    await tester.tap(find.byKey(const ValueKey<String>('mobile-tab-rankings')));
    await tester.pumpAndSettle();
    expect(find.byType(MobileRankingScreen), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('mobile-tab-library')));
    await tester.pumpAndSettle();
    expect(find.byType(MobileLibraryScreen), findsOneWidget);
    expect(_tabBar(tester).currentIndex, 3);

    await tester.tap(find.byKey(const ValueKey<String>('mobile-tab-search')));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSearchScreen), findsOneWidget);
    expect(_tabBar(tester).currentIndex, 4);

    // Back to Home: the same element instance, not a rebuilt screen.
    await tester.tap(find.byKey(const ValueKey<String>('mobile-tab-home')));
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(MobileHomeScreen)), same(homeElement));
    expect(_tabBar(tester).currentIndex, 0);
    expect(_tabBar(tester).overVideo, isTrue);
    expect(_tabBarSurface(tester).variant, GlassVariant.clear);
  });

  testWidgets(
    'mobile poster card renders rank badge, episode count and title',
    (tester) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(
        tester,
        const SizedBox(
          width: 140,
          child: MobilePosterCard(
            card: SeriesCardDto(
              id: 's1',
              title: 'Rainy Night',
              coverUrl: 'https://cdn.test/s1.jpg',
              badge: 'NEW',
              tags: <String>[],
              episodeCount: 24,
              upcoming: false,
            ),
            rank: 2,
          ),
        ),
      );

      expect(find.byType(MobilePosterCard), findsOneWidget);
      expect(find.text('Rainy Night'), findsOneWidget);
      // A rank wins over the upstream badge text.
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('NEW'), findsNothing);
      expect(find.text('24 episodes'), findsOneWidget);
    },
  );

  testWidgets('mobile bottom sheet opens, is labelled and dismisses', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final harness = TestHarness(formFactor: AppFormFactor.mobile);
    await harness.pumpMobile(tester, const _SheetHost());

    await tester.tap(find.text('open-sheet'));
    await tester.pumpAndSettle();

    expect(find.text('Episodes'), findsOneWidget);
    expect(find.bySemanticsLabel('Resize sheet'), findsOneWidget);
    expect(find.bySemanticsLabel('Close'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Episodes'), findsNothing);
    handle.dispose();
  });
}
