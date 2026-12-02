// SPDX-License-Identifier: GPL-3.0-only
// Ranking boards: two-level outer + inner switching and empty-selector fallback.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/features/ranking/ranking_screen.dart';

import 'support/harness.dart';

void main() {
  testWidgets('ranking_board_switch_reloads_and_renders_rank_badges', (
    tester,
  ) async {
    final TestHarness h = TestHarness();
    await h.pump(tester, const RankingScreen());

    final Map<String, Object?> firstSelector = h.bridge
        .callsTo('ranking_boards')
        .first
        .args;
    expect(firstSelector['outer'], 'all');

    final Map<String, Object?> first = h.bridge.callsTo('ranking').first.args;
    expect(first['board'], 'all');
    expect(first['subBoard'], 'ranklist_hot_sc');
    expect(first['page'], 1);

    expect(find.text('#1'), findsOneWidget);
    expect(find.text('#2'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);

    // Switch inner board under the active outer row (`all`).
    await tester.tap(
      find.byKey(const ValueKey<String>('ranking-sub-board-ranklist_hot_play_sc')),
    );
    await tester.pumpAndSettle();

    final Map<String, Object?> innerSwitch = h.bridge
        .callsTo('ranking')
        .last
        .args;
    expect(innerSwitch['board'], 'all');
    expect(innerSwitch['subBoard'], 'ranklist_hot_play_sc');
    expect(innerSwitch['page'], 1);

    // Switch outer content row (`comic_series_rank`), refreshing inner boards.
    await tester.tap(
      find.byKey(const ValueKey<String>('ranking-board-comic_series_rank')),
    );
    await tester.pumpAndSettle();

    final Map<String, Object?> lastSelector = h.bridge
        .callsTo('ranking_boards')
        .last
        .args;
    expect(lastSelector['outer'], 'comic_series_rank');

    final Map<String, Object?> last = h.bridge.callsTo('ranking').last.args;
    expect(last['board'], 'comic_series_rank');
    expect(last['subBoard'], 'comic_series_hot_sc');
    expect(last['page'], 1);

    expect(
      find.byKey(const ValueKey<String>('ranking-sub-board-comic_series_hot_play')),
      findsOneWidget,
    );
    expect(find.text('#1'), findsOneWidget);
    expect(find.text('#2'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('ranking_empty_selector_falls_back_to_default_pills', (
    tester,
  ) async {
    final FakeBridge bridge = FakeBridge(
      rankSelectors: const <String, RankSelectorDto>{
        'all': RankSelectorDto(
          outerSelectedId: '',
          outer: <RankBoardDto>[],
          inner: <RankBoardDto>[],
        ),
      },
    );
    final TestHarness h = TestHarness(bridge: bridge);
    await h.pump(tester, const RankingScreen());

    expect(find.byKey(const ValueKey<String>('ranking-board-all')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ranking-board-human')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ranking-board-comic_series_rank')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ranking-board-ai_playlet')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ranking-sub-board-ranklist_hot_sc')),
      findsNothing,
    );

    final Map<String, Object?> first = h.bridge.callsTo('ranking').first.args;
    expect(first['board'], 'all');
    expect(first['subBoard'], isNull);

    await tester.tap(
      find.byKey(const ValueKey<String>('ranking-board-human')),
    );
    await tester.pumpAndSettle();

    final Map<String, Object?> switched = h.bridge.callsTo('ranking').last.args;
    expect(switched['board'], 'human');
    expect(switched['subBoard'], isNull);

    await h.show(tester, const SizedBox.shrink());
  });
}
