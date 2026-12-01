// SPDX-License-Identifier: GPL-3.0-only
// Detail screen: grouped episodes, jump prompt, resume route and glass drawers.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/features/detail/detail_screen.dart';

import 'support/harness.dart';

/// A 65-episode series, the shape that exercises four group pills.
FakeBridge _dramaWith65Episodes() => FakeBridge(
      episodes: <String, List<EpisodeRefDto>>{
        's1': List<EpisodeRefDto>.generate(
          65,
          (int i) => EpisodeRefDto(
            id: 's1-e${i + 1}',
            number: i + 1,
            title: 'Episode ${i + 1}',
            durationMs: 60000,
          ),
        ),
      },
    );

Finder _episodeTile() => find.byWidgetPredicate((Widget widget) {
      final key = widget.key;
      return key is ValueKey<String> &&
          RegExp(r'^detail-episode-\d+$').hasMatch(key.value);
    });

/// The shared harness captures one- and two-segment destinations only, while the
/// player route has three (`/player/:seriesId/:episodeId`), so navigation tests
/// install a nested router that records into the harness' own log.
Future<void> _pumpOnDetailRoute(
  WidgetTester tester,
  TestHarness harness, {
  String seriesId = 's1',
}) async {
  final router = GoRouter(
    initialLocation: '/detail/$seriesId',
    routes: <RouteBase>[
      GoRoute(
        path: '/detail/:seriesId',
        builder: (BuildContext context, GoRouterState state) =>
            DetailScreen(seriesId: state.pathParameters['seriesId']!),
      ),
      GoRoute(
        path: '/:first',
        builder: (BuildContext context, GoRouterState state) =>
            _capture(harness, state),
      ),
      GoRoute(
        path: '/:first/:second',
        builder: (BuildContext context, GoRouterState state) =>
            _capture(harness, state),
      ),
      GoRoute(
        path: '/:first/:second/:third',
        builder: (BuildContext context, GoRouterState state) =>
            _capture(harness, state),
      ),
    ],
  );
  addTearDown(router.dispose);
  await harness.pump(
    tester,
    Router(
      routerDelegate: router.routerDelegate,
      routeInformationParser: router.routeInformationParser,
      routeInformationProvider: router.routeInformationProvider,
      backButtonDispatcher: router.backButtonDispatcher,
    ),
  );
}

Widget _capture(TestHarness harness, GoRouterState state) {
  harness.navigations.add(state.uri);
  return Scaffold(body: Center(child: Text(state.uri.toString())));
}

void main() {
  testWidgets('detail_groups_episodes_in_chunks_of_20_and_renders_10_per_row',
      (WidgetTester tester) async {
    final harness = TestHarness(bridge: _dramaWith65Episodes());
    await harness.pump(tester, const DetailScreen(seriesId: 's1'));

    for (final start in <int>[1, 21, 41, 61]) {
      expect(
        find.byKey(ValueKey<String>('detail-episode-group-$start')),
        findsOneWidget,
        reason: 'group pill $start must exist',
      );
    }
    expect(find.byKey(const ValueKey<String>('detail-episode-21')), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('detail-episode-group-21')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('detail-episode-21')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('detail-episode-40')), findsOneWidget);

    final tiles = _episodeTile();
    expect(tiles.evaluate().length, 20);

    final perRow = <int, int>{};
    for (final element in tiles.evaluate()) {
      final box = element.renderObject! as RenderBox;
      final dy = box.localToGlobal(Offset.zero).dy.round();
      perRow[dy] = (perRow[dy] ?? 0) + 1;
    }
    expect(perRow.values.reduce(math.max), 10);
  });

  testWidgets('jump_to_episode_navigates_to_exact_episode',
      (WidgetTester tester) async {
    final harness = TestHarness(bridge: _dramaWith65Episodes());
    await _pumpOnDetailRoute(tester, harness);

    await tester.tap(find.byKey(const ValueKey<String>('detail-jump-to-episode')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('detail-jump-dialog')), findsOneWidget);

    await harness.press(tester, LogicalKeyboardKey.digit6);
    await harness.press(tester, LogicalKeyboardKey.digit5);
    await harness.press(tester, LogicalKeyboardKey.enter);

    expect(harness.lastPath, '/player/s1/s1-e65');
  });

  testWidgets('saved_resume_position_is_passed_to_player_route',
      (WidgetTester tester) async {
    final harness = TestHarness();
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

    await _pumpOnDetailRoute(tester, harness);

    expect(find.text('Continue Ep 2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('detail-primary')));
    await tester.pumpAndSettle();

    expect(harness.lastPath, '/player/s1/s1-e2');
    expect(harness.lastQuery['startMs'], '42000');
  });

  testWidgets('producer_drawer_paginates_and_retries_on_error',
      (WidgetTester tester) async {
    final harness = TestHarness();
    harness.bridge.failWith('producer_works');

    await harness.pump(tester, const DetailScreen(seriesId: 's1'));

    await tester.tap(find.byKey(const ValueKey<String>('detail-producer')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('producer-retry')), findsOneWidget);

    harness.bridge.failures.remove('producer_works');
    harness.bridge.respond(
      'producer_works',
      CatalogPageDto(
        items: FakeBridge.defaultCatalog(),
        page: 1,
        hasMore: true,
      ),
    );

    await tester.tap(find.byKey(const ValueKey<String>('producer-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('producer-load-more')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('producer-load-more')));
    await tester.pumpAndSettle();

    expect(harness.bridge.callCount('producer_works'), greaterThanOrEqualTo(2));
    expect(harness.bridge.callsTo('producer_works').last.args['page'], 2);
  });

  testWidgets('menu_key_opens_full_title_dialog_and_restores_focus_on_close',
      (WidgetTester tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const DetailScreen(seriesId: 's1'));

    final titleFinder = find.byKey(const ValueKey<String>('detail-title'));
    final title = tester.widget<Focus>(titleFinder);
    title.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(title.focusNode!.hasPrimaryFocus, isTrue);

    await harness.press(tester, LogicalKeyboardKey.contextMenu);

    expect(
      find.byKey(const ValueKey<String>('detail-full-title-dialog')),
      findsOneWidget,
    );
    expect(find.text('Full Title'), findsWidgets);
    expect(find.text('Fake Drama One'), findsWidgets);

    await tester.tap(
      find.byKey(const ValueKey<String>('detail-full-title-close')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('detail-full-title-dialog')),
      findsNothing,
    );
    expect(title.focusNode!.hasPrimaryFocus, isTrue);
  });
}
