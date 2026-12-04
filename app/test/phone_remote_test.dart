// SPDX-License-Identifier: GPL-3.0-only
// Phone remote: the phone searches and picks, the TV plays. The TV never opens
// its own search screen for a phone query.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/di.dart';
import 'package:redfruit_tv/features/home/home_screen.dart';
import 'package:redfruit_tv/features/search/search_screen.dart';
import 'package:redfruit_tv/router.dart';

import 'support/app_pump.dart';

/// Queues one poll answer and lets the 400 ms poll tick deliver it.
Future<void> _deliver(
  WidgetTester tester,
  FakeBridge bridge,
  PhoneInputPollDto poll,
) async {
  bridge.phoneInputQueue.add(poll);
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pumpAndSettle();
}

PhoneInputPollDto _query(int seq, String query) => PhoneInputPollDto(
  query: PhoneInputQueryDto(seq: seq, query: query),
);

PhoneInputPollDto _pick({
  String seriesId = 's1',
  String title = 'Fake Drama One',
  String firstEpisodeId = 's1-e1',
}) => PhoneInputPollDto(
  pick: PhoneInputPickDto(
    seriesId: seriesId,
    title: title,
    firstEpisodeId: firstEpisodeId,
  ),
);

Future<void> _seedRow(
  ProviderContainer container, {
  String episodeId = 's1-e2',
  int episodeIndex = 2,
  int positionMs = 30000,
}) {
  return container.read(databaseProvider).saveHistory(
    seriesId: 's1',
    title: 'Fake Drama One',
    coverUrl: 'https://cdn.test/s1.jpg',
    episodeId: episodeId,
    episodeIndex: episodeIndex,
    positionMs: positionMs,
    durationMs: 60000,
  );
}

void main() {
  testWidgets('phone_query_searches_and_publishes_results_without_navigating', (
    tester,
  ) async {
    final FakeBridge bridge = FakeBridge();
    final ProviderContainer container = await pumpRedfruitApp(tester, bridge);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(container.read(routerProvider).state.uri.path, '/home');

    await _deliver(tester, bridge, _query(1, 'drama'));

    final List<BridgeCall> searches = bridge.callsTo('search').toList();
    expect(searches, isNotEmpty);
    expect(searches.last.args['query'], 'drama');
    expect(searches.last.args['page'], 1);

    final List<BridgeCall> publishes = bridge
        .callsTo('publish_phone_results')
        .toList();
    expect(publishes, isNotEmpty);
    final BridgeCall publish = publishes.last;
    expect(publish.args['seq'], 1);
    expect(publish.args['error'], isNull);
    final List<PhoneResultItemDto> items =
        publish.args['items']! as List<PhoneResultItemDto>;
    expect(items.map((PhoneResultItemDto item) => item.seriesId), <String>[
      's1',
      's2',
    ]);
    expect(items.first.coverUrl, 'https://cdn.test/s1.jpg');
    expect(items.first.episodeCount, 2);
    expect(items.first.firstEpisodeId, 's1-e1');

    // The TV stays where it was: no search screen, no route change.
    expect(container.read(routerProvider).state.uri.path, '/home');
    expect(find.byType(SearchScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('phone_query_failure_publishes_an_error', (tester) async {
    final FakeBridge bridge = FakeBridge();
    bridge.failWith('search');
    final ProviderContainer container = await pumpRedfruitApp(tester, bridge);
    expect(container.read(routerProvider).state.uri.path, '/home');

    await _deliver(tester, bridge, _query(4, 'drama'));

    final List<BridgeCall> publishes = bridge
        .callsTo('publish_phone_results')
        .toList();
    expect(publishes, isNotEmpty);
    final BridgeCall publish = publishes.last;
    expect(publish.args['seq'], 4);
    expect(publish.args['error'], isNotNull);
    expect(publish.args['items']! as List<PhoneResultItemDto>, isEmpty);
    expect(container.read(routerProvider).state.uri.path, '/home');
  });

  testWidgets('phone_pick_opens_the_player_at_the_resume_point', (
    tester,
  ) async {
    final FakeBridge bridge = FakeBridge();
    final ProviderContainer container = await pumpRedfruitApp(tester, bridge);
    await _seedRow(container);

    await _deliver(tester, bridge, _pick());

    final GoRouter router = container.read(routerProvider);
    expect(router.state.uri.path, '/player/s1/s1-e2');
    expect(router.state.uri.queryParameters['startMs'], '30000');
    expect(find.byType(SearchScreen), findsNothing);
  });

  testWidgets('phone_pick_without_history_opens_the_first_episode', (
    tester,
  ) async {
    final FakeBridge bridge = FakeBridge();
    final ProviderContainer container = await pumpRedfruitApp(tester, bridge);

    await _deliver(tester, bridge, _pick());

    final GoRouter router = container.read(routerProvider);
    expect(router.state.uri.path, '/player/s1/s1-e1');
    expect(router.state.uri.queryParameters['startMs'], '0');
  });

  testWidgets('a_pick_and_a_query_in_one_poll_still_open_the_player', (
    tester,
  ) async {
    final FakeBridge bridge = FakeBridge();
    final ProviderContainer container = await pumpRedfruitApp(tester, bridge);

    // The phone types one more character and taps an already-rendered card
    // inside the same 400 ms window, so the engine hands both channels over in
    // one DTO.
    await _deliver(
      tester,
      bridge,
      PhoneInputPollDto(
        query: PhoneInputQueryDto(seq: 2, query: 'drama'),
        pick: PhoneInputPickDto(
          seriesId: 's1',
          title: 'Fake Drama One',
          firstEpisodeId: 's1-e1',
        ),
      ),
    );

    final GoRouter router = container.read(routerProvider);
    expect(router.state.uri.path, '/player/s1/s1-e1');

    // The query still round-trips, so the phone leaves "Searching…".
    final List<BridgeCall> publishes = bridge
        .callsTo('publish_phone_results')
        .toList();
    expect(publishes, isNotEmpty);
    expect(publishes.last.args['seq'], 2);
    expect(
      publishes.last.args['items']! as List<PhoneResultItemDto>,
      isNotEmpty,
    );
  });

  testWidgets('a_blank_query_publishes_nothing', (tester) async {
    final FakeBridge bridge = FakeBridge();
    final ProviderContainer container = await pumpRedfruitApp(tester, bridge);

    await _deliver(
      tester,
      bridge,
      PhoneInputPollDto(query: PhoneInputQueryDto(seq: 5, query: '   ')),
    );

    expect(bridge.callsTo('publish_phone_results'), isEmpty);
    expect(bridge.callsTo('search'), isEmpty);
    expect(container.read(routerProvider).state.uri.path, '/home');
  });

  testWidgets('phone_pick_while_a_player_is_open_pushes_a_new_player', (
    tester,
  ) async {
    final FakeBridge bridge = FakeBridge();
    final ProviderContainer container = await pumpRedfruitApp(tester, bridge);
    final GoRouter router = container.read(routerProvider);
    router.go('/player/s2/s2-e1?startMs=0');
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/player/s2/s2-e1');

    await _deliver(tester, bridge, _pick());

    expect(router.state.uri.path, '/player/s1/s1-e1');
    expect(router.canPop(), isTrue);

    router.pop();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/player/s2/s2-e1');
  });
}
