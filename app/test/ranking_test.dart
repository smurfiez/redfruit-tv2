// SPDX-License-Identifier: GPL-3.0-only
// Ranking boards: board switching reloads the page and keeps rank badges.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/features/ranking/ranking_screen.dart';

import 'support/harness.dart';

void main() {
  testWidgets('ranking_board_switch_reloads_and_renders_rank_badges', (
    tester,
  ) async {
    final TestHarness h = TestHarness();
    await h.pump(tester, const RankingScreen());

    final Map<String, Object?> first = h.bridge.callsTo('ranking').first.args;
    expect(first['board'], 'hot-drama');
    expect(first['page'], 1);

    expect(find.text('#1'), findsOneWidget);
    expect(find.text('#2'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('ranking-board-comic')));
    await tester.pumpAndSettle();

    final Map<String, Object?> last = h.bridge.callsTo('ranking').last.args;
    expect(last['board'], 'comic');
    expect(last['page'], 1);

    expect(find.text('#1'), findsOneWidget);
    expect(find.text('#2'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);

    await h.show(tester, const SizedBox.shrink());
  });
}
