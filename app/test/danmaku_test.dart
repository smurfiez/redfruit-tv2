// SPDX-License-Identifier: GPL-3.0-only
// Canvas danmaku: windowed paging stops at `atEnd`, one painter renders all.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/features/player/danmaku_overlay.dart';
import 'package:redfruit_tv/features/player/player_screen.dart';

import 'support/harness.dart';

const ValueKey<String> _layer = ValueKey<String>('player-danmaku');
const ValueKey<String> _canvas = ValueKey<String>('player-danmaku-canvas');

void main() {
  testWidgets('danmaku_stops_paging_when_at_end_is_true', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );

    // No window is asked for before the duration is known.
    expect(h.bridge.callCount('timed_danmaku'), 0);

    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 5),
        duration: Duration(minutes: 10),
      ),
    );
    await tester.pumpAndSettle();

    expect(h.bridge.callCount('timed_danmaku'), 1);
    expect(find.byKey(_layer), findsOneWidget);
    expect(find.byKey(_canvas), findsOneWidget);

    final firstPainter =
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter! as DanmakuPainter;
    expect(
      firstPainter.items.map((dynamic item) => item.text),
      containsAll(<String>['first', 'second', 'third']),
    );

    // Keep playing well past several window boundaries.
    for (final int seconds in <int>[40, 70, 120, 260]) {
      h.player.emit(
        PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: seconds),
          duration: const Duration(minutes: 10),
        ),
      );
      await h.advance(tester, const Duration(seconds: 2));
    }

    expect(h.bridge.callCount('timed_danmaku'), 1);

    final painter =
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter! as DanmakuPainter;
    expect(painter.items, isNotEmpty);
  });
}
