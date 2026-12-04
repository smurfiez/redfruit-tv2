// SPDX-License-Identifier: GPL-3.0-only
// Detail screen: grouped episodes, jump prompt, resume route and glass drawers.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/features/detail/detail_screen.dart';
import 'package:redfruit_tv/features/player/player_screen.dart';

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

/// Two related works with synopses, the shape the rail and drawer tests need.
List<RelatedWorkDto> _relatedFixture() => <RelatedWorkDto>[
  RelatedWorkDto(
    series: const SeriesCardDto(
      id: 'r1',
      title: 'Related One',
      coverUrl: 'https://cdn.test/r1.jpg',
      badge: 'Hot',
      tags: <String>['drama'],
      episodeCount: 2,
      firstEpisodeId: 'r1-e1',
      synopsis: 'First related synopsis.',
      upcoming: false,
    ),
    seasonNumber: 2,
    upcoming: false,
  ),
  RelatedWorkDto(
    series: const SeriesCardDto(
      id: 'r2',
      title: 'Related Two',
      coverUrl: 'https://cdn.test/r2.jpg',
      badge: 'New',
      tags: <String>['drama'],
      episodeCount: 1,
      firstEpisodeId: 'r2-e1',
      synopsis: 'Second related synopsis.',
      upcoming: false,
    ),
    seasonNumber: 3,
    upcoming: false,
  ),
];

/// A detail payload whose second tag is multi-byte, to prove URL encoding.
SeriesDetailDto _taggedDetail() => const SeriesDetailDto(
  id: 's1',
  title: 'Fake Drama One',
  coverUrl: 'https://cdn.test/s1.jpg',
  description: 'A fake description.',
  tags: <String>['drama', '都市生活'],
  statusLabel: 'Completed',
  totalEpisodes: 2,
  producer: ProducerInfoDto(id: 'producer-1', name: 'Fake Studio'),
  upcoming: false,
  episodes: <EpisodeRefDto>[
    EpisodeRefDto(id: 's1-e1', number: 1, title: 'Episode 1', durationMs: 60000),
    EpisodeRefDto(id: 's1-e2', number: 2, title: 'Episode 2', durationMs: 60000),
  ],
);

/// Focuses the row widget's own [Focus] node (the first row in a drawer).
Future<void> _focusRow(WidgetTester tester, String rowKey) async {
  final focus = tester.widget<Focus>(
    find
        .descendant(
          of: find.byKey(ValueKey<String>(rowKey)),
          matching: find.byType(Focus),
        )
        .first,
  );
  focus.focusNode!.requestFocus();
  await tester.pumpAndSettle();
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

  testWidgets('producer_drawer_traps_focus_and_opens_work_via_dpad',
      (WidgetTester tester) async {
    final harness = TestHarness();
    // An ancestor spy proves the drawer consumes direction keys: if the trap
    // regressed, the key would bubble past DetailScreen to this Focus.
    final List<LogicalKeyboardKey> leakedKeys = <LogicalKeyboardKey>[];
    harness.bridge.respond(
      'producer_works',
      CatalogPageDto(
        items: const <SeriesCardDto>[
          SeriesCardDto(
            id: 'p1',
            title: 'Producer Work One',
            coverUrl: 'https://cdn.test/p1.jpg',
            badge: 'Hot',
            tags: <String>['drama'],
            episodeCount: 2,
            firstEpisodeId: 'p1-e1',
            upcoming: false,
          ),
          SeriesCardDto(
            id: 'p2',
            title: 'Producer Work Two',
            coverUrl: 'https://cdn.test/p2.jpg',
            badge: '',
            tags: <String>['drama'],
            episodeCount: 1,
            firstEpisodeId: 'p2-e1',
            upcoming: false,
          ),
        ],
        page: 1,
        hasMore: false,
      ),
    );

    await harness.pump(
      tester,
      Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (FocusNode node, KeyEvent event) {
          if (event is KeyDownEvent) leakedKeys.add(event.logicalKey);
          return KeyEventResult.ignored;
        },
        child: const DetailScreen(seriesId: 's1'),
      ),
    );

    await tester.tap(find.byKey(const ValueKey<String>('detail-producer')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('producer-close')), findsOneWidget);

    // Focus jumped into the drawer and landed on the first work row; the
    // background DetailScreen widgets are no longer focusable.
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'producer-work-first',
    );
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot('detail-producer'),
    );

    // LEFT/UP point at the body behind the drawer. The trap must consume them
    // (no leak past the drawer) and keep focus on a drawer node.
    leakedKeys.clear();
    await harness.press(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      startsWith('producer-'),
    );
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot('detail-title'),
    );
    expect(
      leakedKeys,
      isEmpty,
      reason: 'the drawer scope must consume LEFT instead of letting it '
          'bubble to the background',
    );

    await harness.press(tester, LogicalKeyboardKey.arrowUp);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      startsWith('producer-'),
    );
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot('detail-title'),
    );
    expect(
      leakedKeys,
      isEmpty,
      reason: 'the drawer scope must consume UP instead of letting it '
          'bubble to the background',
    );

    // BACK closes the drawer and restores focus to the pill that opened it.
    await harness.press(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(const ValueKey<String>('producer-close')), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'detail-producer');

    // Reopening with OK puts focus back in the drawer; OK then opens the work.
    await harness.press(tester, LogicalKeyboardKey.select);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'producer-work-first',
    );

    await harness.press(tester, LogicalKeyboardKey.select);
    expect(harness.lastPath, '/detail/p1');
  });

  testWidgets('producer_drawer_retry_focused_on_error',
      (WidgetTester tester) async {
    final harness = TestHarness();
    harness.bridge.failWith('producer_works');

    await harness.pump(tester, const DetailScreen(seriesId: 's1'));

    await tester.tap(find.byKey(const ValueKey<String>('detail-producer')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('producer-retry')), findsOneWidget);
    // Empty + error: Retry is the target, not the close pill.
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'producer-retry');

    await harness.press(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(const ValueKey<String>('producer-retry')), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'detail-producer');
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

  testWidgets('player_favorite_toggle_refreshes_the_detail_pill_on_back', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    // A nested router with the real player route, so the whole
    // Detail → Player → HUD Favorite → BACK seam runs end to end.
    final router = GoRouter(
      initialLocation: '/detail/s1',
      routes: <RouteBase>[
        GoRoute(
          path: '/detail/:seriesId',
          builder: (BuildContext context, GoRouterState state) =>
              DetailScreen(seriesId: state.pathParameters['seriesId']!),
        ),
        GoRoute(
          path: '/player/:seriesId/:episodeId',
          builder: (BuildContext context, GoRouterState state) => PlayerScreen(
            seriesId: state.pathParameters['seriesId']!,
            episodeId: state.pathParameters['episodeId']!,
          ),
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

    // The pill starts on "Favorite".
    expect(find.text('Favorite'), findsOneWidget);

    // Detail → Player.
    await tester.tap(find.byKey(const ValueKey<String>('detail-primary')));
    await tester.pumpAndSettle();
    harness.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 8),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    // HUD Favorite: the write lands in Drift and in the revision signal.
    await harness.press(tester, LogicalKeyboardKey.contextMenu);
    await tester.tap(
      find.byKey(const ValueKey<String>('player-hud-favorite')),
    );
    await tester.pumpAndSettle();
    expect(await harness.database.favorites(), isNotEmpty);

    // BACK peels the HUD, then leaves the player for the detail route, which
    // re-read only the favourite row.
    await harness.press(tester, LogicalKeyboardKey.escape);
    expect(
      find.byKey(const ValueKey<String>('player-hud')),
      findsNothing,
      reason: 'the first BACK hides the HUD',
    );
    await harness.press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('player-hud')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey<String>('detail-favorite')), findsOneWidget);
    expect(find.text('Remove Favorite'), findsOneWidget);
    expect(find.text('Favorite'), findsNothing);
  });

  testWidgets('synopsis_is_static_text_and_never_takes_focus', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await _pumpOnDetailRoute(tester, harness);

    final Finder synopsis = find.byKey(
      const ValueKey<String>('detail-synopsis'),
    );
    expect(synopsis, findsOneWidget);
    // The key sits on the Text itself, never on a Focus wrapper.
    final Text text = tester.widget<Text>(synopsis);
    expect(text.maxLines, 3);
    expect(text.overflow, TextOverflow.ellipsis);

    final Focus title = tester.widget<Focus>(
      find.byKey(const ValueKey<String>('detail-title')),
    );
    title.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.press(tester, LogicalKeyboardKey.arrowLeft);

    expect(synopsis, findsOneWidget);
    expect(tester.widget(synopsis), isA<Text>());
    expect(
      FocusManager.instance.primaryFocus?.debugLabel ?? '',
      isNot(contains('synopsis')),
    );
  });

  testWidgets('tag_pill_navigates_to_the_encoded_discover_filter', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    harness.bridge.respond('series_detail', _taggedDetail());
    await _pumpOnDetailRoute(tester, harness);

    await tester.tap(find.byKey(const ValueKey<String>('detail-tag-1')));
    await tester.pumpAndSettle();

    expect(harness.lastPath, '/discover');
    expect(harness.lastQuery['tag'], '都市生活');
    expect(
      harness.lastLocation.toString(),
      contains('tag=%E9%83%BD%E5%B8%82%E7%94%9F%E6%B4%BB'),
      reason: 'the tag must be URI-encoded in the destination',
    );
  });

  testWidgets('related_rail_renders_every_work_and_view_all_opens_drawer', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    harness.bridge.respond('related_works', _relatedFixture());
    await _pumpOnDetailRoute(tester, harness);

    expect(
      find.byKey(const ValueKey<String>('detail-related-rail')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('detail-related-card-r1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('detail-related-card-r2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('detail-related-card-s1')),
      findsNothing,
    );

    final Finder viewAll = find.byKey(
      const ValueKey<String>('detail-related-view-all'),
    );
    await tester.ensureVisible(viewAll);
    await tester.pumpAndSettle();
    await tester.tap(viewAll);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('related-close')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('related-work-r1')),
      findsOneWidget,
    );
  });

  testWidgets('producer_rail_renders_page_one_and_drawer_reuses_it', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DetailScreen(seriesId: 's1'));

    expect(
      find.byKey(const ValueKey<String>('detail-producer-rail')),
      findsOneWidget,
    );
    for (final SeriesCardDto card in harness.bridge.catalog) {
      expect(
        find.byKey(ValueKey<String>('detail-producer-card-${card.id}')),
        findsOneWidget,
        reason: 'page-1 item ${card.id} must be on the rail',
      );
    }
    final int callsBefore = harness.bridge.callCount('producer_works');
    expect(callsBefore, 1);

    final Finder viewAll = find.byKey(
      const ValueKey<String>('detail-producer-view-all'),
    );
    await tester.ensureVisible(viewAll);
    await tester.pumpAndSettle();
    await tester.tap(viewAll);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('producer-close')),
      findsOneWidget,
    );
    expect(
      harness.bridge.callCount('producer_works'),
      callsBefore,
      reason: 'the drawer must reuse the rail page-1 fetch',
    );
  });

  testWidgets('related_drawer_shows_synopsis_and_localized_season', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness(locale: 'zh');
    harness.bridge.respond('related_works', _relatedFixture());
    await harness.pump(tester, const DetailScreen(seriesId: 's1'));

    await tester.tap(find.byKey(const ValueKey<String>('detail-related')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('related-synopsis-r1')),
      findsOneWidget,
    );
    expect(find.text('First related synopsis.'), findsOneWidget);
    // The rail behind the drawer also badges season 2, so scope to the row.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('related-work-r1')),
        matching: find.text('第 2 季'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('back_with_focus_on_a_related_row_closes_only_the_drawer', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    harness.bridge.respond('related_works', _relatedFixture());
    await harness.pump(tester, const DetailScreen(seriesId: 's1'));

    await tester.tap(find.byKey(const ValueKey<String>('detail-related')));
    await tester.pumpAndSettle();
    await _focusRow(tester, 'related-work-r1');

    await harness.press(tester, LogicalKeyboardKey.escape);

    expect(find.byKey(const ValueKey<String>('related-close')), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('detail-related')),
      findsOneWidget,
    );
  });

  testWidgets('pop_route_with_the_drawer_open_closes_the_drawer_only', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    harness.bridge.respond('related_works', _relatedFixture());
    await harness.pump(tester, const DetailScreen(seriesId: 's1'));

    await tester.tap(find.byKey(const ValueKey<String>('detail-related')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('related-close')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('related-close')), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('detail-related')),
      findsOneWidget,
    );
  });
}
