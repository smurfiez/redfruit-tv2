// SPDX-License-Identifier: GPL-3.0-only
// Phone Home reels: paging, preview ownership, routes and favourites.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/favorite_revision.dart';
import 'package:redfruit_tv/core/form_factor.dart';
import 'package:redfruit_tv/features/home/home_controller.dart';
import 'package:redfruit_tv/features/mobile/home/mobile_home_screen.dart';
import 'package:redfruit_tv/features/mobile/mobile_app_shell.dart';
import 'package:redfruit_tv/features/mobile/mobile_favorites_provider.dart';

import 'support/harness.dart';

/// Wraps the reels in the shell scope so a test can drive branch selection.
class _ScopedHome extends StatelessWidget {
  const _ScopedHome({required this.active});

  final ValueNotifier<bool> active;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: active,
      builder: (BuildContext context, bool value, Widget? child) =>
          MobileActiveBranchScope(homeActive: value, child: child!),
      child: const MobileHomeScreen(),
    );
  }
}

Future<TestHarness> _pumpHome(
  WidgetTester tester, {
  TestHarness? harness,
  ValueNotifier<bool>? active,
}) async {
  final test = harness ?? TestHarness(formFactor: AppFormFactor.mobile);
  await test.pumpMobile(
    tester,
    active == null ? const MobileHomeScreen() : _ScopedHome(active: active),
  );
  return test;
}

Finder get _reels => find.byKey(const ValueKey<String>('mobile-home-reels'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('vertical swipe advances the reels and opens the next preview', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpHome(tester);
    final container = harness.container;

    expect(container.read(homeControllerProvider).index, 0);
    expect(harness.player.opens, hasLength(1));
    expect(harness.player.opens.single.url, contains('fake-stream-1'));

    // One vertical page: the feed is a reels PageView, so the gesture is a drag.
    await tester.drag(_reels, const Offset(0, -700));
    await tester.pumpAndSettle();
    // `selectIndex` debounces the stream resolve by 250 ms.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(container.read(homeControllerProvider).index, 1);
    expect(harness.player.opens, hasLength(2));
    expect(harness.player.opens.last.url, contains('fake-stream-2'));
    // The outgoing preview is paused before the new one is resolved.
    expect(harness.player.pauseCount, greaterThan(0));
  });

  testWidgets('Watch CTA resumes the saved episode with startMs', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness(formFactor: AppFormFactor.mobile);
    await harness.database.saveHistory(
      seriesId: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      episodeId: 's1-e2',
      episodeIndex: 2,
      positionMs: 42000,
      durationMs: 60000,
      totalEpisodes: 2,
    );

    await _pumpHome(tester, harness: harness);

    final cta = find.byKey(const ValueKey<String>('mobile-home-watch-cta'));
    expect(cta, findsWidgets);
    await tester.tap(cta.first);
    await tester.pumpAndSettle();

    expect(harness.lastPath, '/player/s1/s1-e2');
    expect(harness.lastQuery['startMs'], '42000');
  });

  testWidgets('Details rail button pushes the detail route', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpHome(tester);

    await tester.tap(find.byKey(const ValueKey<String>('mobile-home-details')));
    await tester.pumpAndSettle();

    expect(harness.lastPath, '/detail/s1');
  });

  testWidgets('favorite from the reels persists to Drift', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpHome(tester);

    expect(await harness.database.favorites(), isEmpty);
    expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('mobile-home-favorite')),
    );
    await tester.pumpAndSettle();

    final rows = await harness.database.favorites();
    expect(rows.map((row) => row.seriesId), <String>['s1']);
    // The shared revision tells Detail/Player to re-read their copy.
    expect(harness.container.read(favoriteRevisionProvider), 1);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    expect(harness.container.read(mobileFavoritesProvider), contains('s1'));
  });

  testWidgets('leaving the Home branch pauses and detaches the preview', (
    WidgetTester tester,
  ) async {
    final active = ValueNotifier<bool>(true);
    addTearDown(active.dispose);
    final harness = await _pumpHome(tester, active: active);
    harness.player.autoPip = true;

    expect(harness.player.opens, hasLength(1));

    // Another tab becomes visible: IndexedStack keeps Home mounted, so only the
    // shell scope can tell it to stop.
    active.value = false;
    await tester.pumpAndSettle();

    expect(harness.player.pauseCount, greaterThan(0));
    expect(harness.bridge.callsTo('stop_stream_proxy'), isNotEmpty);

    // Coming back re-attaches and re-resolves the preview.
    final opensBefore = harness.player.opens.length;
    active.value = true;
    await tester.pumpAndSettle();
    expect(harness.player.opens.length, greaterThan(opensBefore));
    // Home always keeps auto-PiP off.
    expect(harness.player.autoPip, isFalse);
  });

  testWidgets('a backgrounded app pauses the preview and resume re-attaches', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpHome(tester);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pumpAndSettle();
    expect(harness.player.pauseCount, greaterThan(0));

    final opensBefore = harness.player.opens.length;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(harness.player.opens.length, greaterThan(opensBefore));
  });

  testWidgets(
    'a pushed cover route detaches the reels and popping re-attaches',
    (WidgetTester tester) async {
      final harness = await _pumpHome(tester);
      expect(harness.player.opens, hasLength(1));

      final pausesBefore = harness.player.pauseCount;
      await tester.tap(
        find.byKey(const ValueKey<String>('mobile-home-details')),
      );
      await tester.pumpAndSettle();

      // The detail page is a root-level route; Home's branch ModalRoute stays
      // current, so only the router listener can stop the reel audio here.
      expect(find.byKey(const ValueKey<String>('navigation-target')), findsOne);
      expect(harness.player.pauseCount, greaterThan(pausesBefore));

      final opensBefore = harness.player.opens.length;
      Navigator.of(
        tester.element(find.byKey(const ValueKey<String>('navigation-target'))),
      ).pop();
      await tester.pumpAndSettle();

      // Popping back re-attaches and re-resolves the preview.
      expect(harness.player.opens.length, greaterThan(opensBefore));
    },
  );
}
