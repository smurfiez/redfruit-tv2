// SPDX-License-Identifier: GPL-3.0-only
// Canvas danmaku: windowed paging stops at `atEnd`, one painter renders all.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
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

  testWidgets('danmaku_fetches_full_duration_and_pages_past_30s', (
    WidgetTester tester,
  ) async {
    final bridge = _WindowedDanmakuBridge();
    final h = TestHarness(bridge: bridge);
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );

    // The first window must carry the FULL episode duration, not 30000:
    // Rust rejects `start_ms >= duration_ms` and marks at_end against it.
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 5),
        duration: Duration(minutes: 2),
      ),
    );
    await tester.pumpAndSettle();

    expect(bridge.callCount('timed_danmaku'), 1);
    final first = bridge.callsTo('timed_danmaku').first;
    expect(first.args['startMs'], 0);
    expect(first.args['durationMs'], 120000);

    final painter1 =
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter! as DanmakuPainter;
    expect(
      painter1.items.map((DanmakuDto item) => item.text),
      contains('early'),
    );

    // Playback crosses the 30s boundary; window 1 answered atEnd=false, so
    // the next window (starting at 30s) is fetched, again with the full
    // duration — not min(30000, duration - start) which would error in Rust.
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 40),
        duration: Duration(minutes: 2),
      ),
    );
    await tester.pumpAndSettle();

    expect(bridge.callCount('timed_danmaku'), 2);
    final second = bridge.callsTo('timed_danmaku').toList()[1];
    expect(second.args['startMs'], 30000);
    expect(second.args['durationMs'], 120000);

    final painter2 =
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter! as DanmakuPainter;
    expect(
      painter2.items.map((DanmakuDto item) => item.text),
      containsAll(<String>['early', 'past-thirty']),
    );

    // Window 2 answered atEnd=true, so playing past further boundaries
    // stops paging.
    for (final int seconds in <int>[70, 100]) {
      h.player.emit(
        PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: seconds),
          duration: const Duration(minutes: 2),
        ),
      );
      await h.advance(tester, const Duration(seconds: 2));
    }
    expect(bridge.callCount('timed_danmaku'), 2);
  });

  testWidgets('danmaku_clock_advances_without_widget_rebuild', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );

    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 5),
        duration: Duration(minutes: 10),
      ),
    );
    await tester.pumpAndSettle();

    // The ticker froze at base + stale clamp (400ms) while settling.
    var painter =
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter! as DanmakuPainter;
    final ValueNotifier<double> clock = painter.clockMs;
    expect(clock.value, closeTo(5400, 100));
    var repaints = 0;
    clock.addListener(() => repaints++);

    // A position change rebuilds the widget and re-arms the ticker.
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 6),
        duration: Duration(minutes: 10),
      ),
    );
    await tester.pump();
    await tester.pump();
    painter =
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter! as DanmakuPainter;
    expect(identical(painter.clockMs, clock), isTrue);
    expect(clock.value, 6000);
    expect(repaints, greaterThanOrEqualTo(1));

    // No rebuild happens, yet the ticker repaints the painter through the
    // live notifier value and the painter itself sees the new clock.
    await tester.pump(const Duration(milliseconds: 150));
    expect(
      identical(
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter,
        painter,
      ),
      isTrue,
    );
    expect(repaints, greaterThan(1));
    expect(clock.value, closeTo(6150, 40));
    expect(
      painter.visible.map((DanmakuDto item) => item.text),
      contains('first'),
    );
  });

  testWidgets('danmaku_does_not_refetch_window_zero_during_normal_playback', (
    WidgetTester tester,
  ) async {
    final bridge = _MultiWindowDanmakuBridge();
    final h = TestHarness(bridge: bridge);
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );

    // Initial tick at 5s fetches window 0 (nextCursor: "30000", atEnd: false).
    for (final int seconds in <int>[5, 6, 7, 10, 20]) {
      h.player.emit(
        PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: seconds),
          duration: const Duration(minutes: 2),
        ),
      );
      await tester.pumpAndSettle();
    }

    // Must fetch window 0 only once while posMs < 25s.
    expect(bridge.callCount('timed_danmaku'), 1);
    expect(bridge.callsTo('timed_danmaku').single.args['startMs'], 0);

    // Once playback reaches 26s+ (within 5s of 30s), window 30000 is fetched
    // and window 0 is never re-fetched on subsequent ticks.
    for (final int seconds in <int>[26, 27, 35, 45]) {
      h.player.emit(
        PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: seconds),
          duration: const Duration(minutes: 2),
        ),
      );
      await tester.pumpAndSettle();
    }

    final starts = bridge
        .callsTo('timed_danmaku')
        .map((BridgeCall call) => call.args['startMs'] as int)
        .toList();
    expect(starts, <int>[0, 30000]);
  });

  test('danmaku_layout_cache_key_quantises_opacity_and_fades_the_shadow', () {
    final cache = <String, TextPainter>{};
    final clock = ValueNotifier<double>(1000);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    DanmakuPainter painterAt(double opacity) => DanmakuPainter(
      items: <DanmakuDto>[
        const DanmakuDto(id: 'a', text: 'hi', atMs: 1000),
      ],
      clockMs: clock,
      opacity: opacity,
      fontScale: 1,
      maxLanes: 2,
      travelMs: 9000,
      textCache: cache,
    );

    painterAt(0.8).paint(canvas, const Size(800, 200));
    // Quantised to hundredths, mirroring `fontScale`'s two fixed decimals.
    expect(cache.keys, <String>['a|1.00|80']);

    // Same opacity reuses the cached layout instead of re-shaping the text.
    painterAt(0.8).paint(canvas, const Size(800, 200));
    expect(cache.length, 1);

    painterAt(0.5).paint(canvas, const Size(800, 200));
    expect(cache.keys, contains('a|1.00|50'));

    // Both the text and its 0xCC shadow are alpha-scaled; scaling only the
    // text would leave the shadow opaque and break the fade.
    final style = (cache['a|1.00|50']!.text! as TextSpan).style!;
    expect(style.color!.a, closeTo(0.5, 0.01));
    expect(style.shadows!.single.color.a, closeTo(0.8 * 0.5, 0.02));
    recorder.endRecording();
  });

  testWidgets('danmaku_prunes_bullets_far_behind_the_playhead_only', (
    WidgetTester tester,
  ) async {
    final bridge = _LongTimelineDanmakuBridge();
    final h = TestHarness(bridge: bridge);
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );

    // Page through ~3 minutes of a 10-minute episode.
    for (final int seconds in <int>[5, 30, 60, 90, 120, 150, 180]) {
      h.player.emit(
        PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: seconds),
          duration: const Duration(minutes: 10),
        ),
      );
      await tester.pumpAndSettle();
    }

    var painter =
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter! as DanmakuPainter;
    final texts = painter.items.map((DanmakuDto item) => item.text).toList();
    // Bullets from window 0 are past the retain window and are dropped.
    expect(texts, isNot(contains('w0')));
    // The recent windows are kept, in ascending `atMs` order.
    expect(texts, containsAll(<String>['w60000', 'w180000']));
    final atMs = painter.items.map((DanmakuDto item) => item.atMs).toList();
    expect(atMs, orderedEquals(<int>[...atMs]..sort()));

    // Seek back 60 s into an already-fetched window: no refetch happens, so
    // those bullets have to still be in `items`.
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 120),
        duration: Duration(minutes: 10),
      ),
    );
    await tester.pumpAndSettle();
    expect(bridge.callCount('timed_danmaku'), 7);
    painter =
        tester.widget<CustomPaint>(find.byKey(_canvas)).painter! as DanmakuPainter;
    expect(
      painter.items.map((DanmakuDto item) => item.text),
      contains('w120000'),
    );
  });
}

/// FakeBridge whose danmaku windows page via `nextCursor` with `atEnd`
/// false on the first window, so subsequent windows past 30s get fetched.
class _WindowedDanmakuBridge extends FakeBridge {
  _WindowedDanmakuBridge();

  @override
  Future<DanmakuWindowDto> timedDanmaku({
    required String seriesId,
    required String episodeId,
    required int startMs,
    required int durationMs,
    String? cursor,
  }) {
    calls.add(
      BridgeCall('timed_danmaku', <String, Object?>{
        'seriesId': seriesId,
        'episodeId': episodeId,
        'startMs': startMs,
        'durationMs': durationMs,
        'cursor': cursor,
      }),
    );
    final DanmakuWindowDto window;
    if (startMs == 0) {
      window = const DanmakuWindowDto(
        items: <DanmakuDto>[
          DanmakuDto(id: 'w1', text: 'early', atMs: 1000, color: '#ffffff'),
        ],
        nextCursor: '30000',
        atEnd: false,
      );
    } else {
      window = const DanmakuWindowDto(
        items: <DanmakuDto>[
          DanmakuDto(
            id: 'w2',
            text: 'past-thirty',
            atMs: 31000,
            color: '#ffffff',
          ),
        ],
        atEnd: true,
      );
    }
    return Future<DanmakuWindowDto>.value(window);
  }
}

/// FakeBridge that continues returning `atEnd: false` with a 60000 cursor for
/// window 30000 so regression tests prove window 0 is never re-fetched.
class _MultiWindowDanmakuBridge extends FakeBridge {
  _MultiWindowDanmakuBridge();

  @override
  Future<DanmakuWindowDto> timedDanmaku({
    required String seriesId,
    required String episodeId,
    required int startMs,
    required int durationMs,
    String? cursor,
  }) {
    calls.add(
      BridgeCall('timed_danmaku', <String, Object?>{
        'seriesId': seriesId,
        'episodeId': episodeId,
        'startMs': startMs,
        'durationMs': durationMs,
        'cursor': cursor,
      }),
    );
    final DanmakuWindowDto window;
    if (startMs == 0) {
      window = const DanmakuWindowDto(
        items: <DanmakuDto>[
          DanmakuDto(id: 'w1', text: 'early', atMs: 1000, color: '#ffffff'),
        ],
        nextCursor: '30000',
        atEnd: false,
      );
    } else if (startMs == 30000) {
      window = const DanmakuWindowDto(
        items: <DanmakuDto>[
          DanmakuDto(
            id: 'w2',
            text: 'past-thirty',
            atMs: 31000,
            color: '#ffffff',
          ),
        ],
        nextCursor: '60000',
        atEnd: false,
      );
    } else {
      window = const DanmakuWindowDto(
        items: <DanmakuDto>[],
        atEnd: true,
      );
    }
    return Future<DanmakuWindowDto>.value(window);
  }
}

/// FakeBridge that keeps answering `atEnd: false` with one bullet per window,
/// so a long playback run accumulates windows and exercises pruning.
class _LongTimelineDanmakuBridge extends FakeBridge {
  _LongTimelineDanmakuBridge();

  @override
  Future<DanmakuWindowDto> timedDanmaku({
    required String seriesId,
    required String episodeId,
    required int startMs,
    required int durationMs,
    String? cursor,
  }) {
    calls.add(
      BridgeCall('timed_danmaku', <String, Object?>{
        'seriesId': seriesId,
        'episodeId': episodeId,
        'startMs': startMs,
        'durationMs': durationMs,
        'cursor': cursor,
      }),
    );
    return Future<DanmakuWindowDto>.value(
      DanmakuWindowDto(
        items: <DanmakuDto>[
          DanmakuDto(
            id: 'w$startMs',
            text: 'w$startMs',
            atMs: startMs + 1000,
            color: '#ffffff',
          ),
        ],
        nextCursor: '${startMs + 30000}',
        atEnd: false,
      ),
    );
  }
}
