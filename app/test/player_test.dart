// SPDX-License-Identifier: GPL-3.0-only
// Fullscreen player: remote-key map, HUD layers, quality and rotation.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/features/player/player_screen.dart';

import 'support/harness.dart';

const ValueKey<String> _hud = ValueKey<String>('player-hud');
const ValueKey<String> _tray = ValueKey<String>('player-episode-tray');
const ValueKey<String> _strip = ValueKey<String>('player-progress-strip');

void main() {
  testWidgets('ok_pauses_and_opens_hud_second_ok_resumes_and_hides', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );

    // Startup: one proxy for the requested episode, opened from the top.
    expect(h.bridge.callCount('start_stream_proxy'), 1);
    expect(h.player.opens.single.url, contains('fake-stream-1'));
    expect(h.player.opens.single.startAt, Duration.zero);

    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration.zero,
        duration: Duration(seconds: 60),
        videoSize: Size(1920, 1080),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(_hud), findsNothing);

    await h.press(tester, LogicalKeyboardKey.select);
    expect(h.player.current.state, PlayerLifecycle.paused);
    expect(find.byKey(_hud), findsOneWidget);

    await h.press(tester, LogicalKeyboardKey.select);
    expect(h.player.current.state, PlayerLifecycle.playing);
    await h.advance(tester, const Duration(milliseconds: 400));
    expect(find.byKey(_hud), findsNothing);
  });

  testWidgets('menu_opens_hud_without_pausing', (WidgetTester tester) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 12),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    await h.press(tester, LogicalKeyboardKey.contextMenu);

    expect(find.byKey(_hud), findsOneWidget);
    expect(h.player.current.state, PlayerLifecycle.playing);
    expect(h.player.seeks, isEmpty);
  });

  testWidgets(
    'left_right_seek_and_up_down_switch_episode_with_long_press_debounce',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.pump(
        tester,
        const PlayerScreen(seriesId: 's3', episodeId: 's3-e3'),
      );
      h.player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: 30),
          duration: Duration(seconds: 100),
        ),
      );
      await tester.pumpAndSettle();

      await h.press(tester, LogicalKeyboardKey.arrowRight);
      expect(h.player.seeks.last, const Duration(seconds: 40));
      expect(find.byKey(const ValueKey<String>('player-seek-badge')), findsOneWidget);

      await h.press(tester, LogicalKeyboardKey.arrowLeft);
      expect(h.player.seeks.last, const Duration(seconds: 30));

      final before = h.bridge.callCount('start_stream_proxy');
      await h.press(tester, LogicalKeyboardKey.arrowUp);
      expect(h.bridge.callCount('start_stream_proxy'), before + 1);
      // A second UP inside the debounce window must not switch again.
      await h.press(tester, LogicalKeyboardKey.arrowUp);
      expect(h.bridge.callCount('start_stream_proxy'), before + 1);
      expect(
        h.bridge.callsTo('start_stream_proxy').last.args['videoId'],
        's3-e2',
      );
    },
  );

  testWidgets('quality_switch_restarts_proxy_and_preserves_position', (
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
        position: Duration(seconds: 42),
        duration: Duration(seconds: 100),
        videoSize: Size(1920, 1080),
      ),
    );
    await tester.pumpAndSettle();

    // MENU reveals the HUD without touching play state.
    await h.press(tester, LogicalKeyboardKey.contextMenu);
    await tester.tap(find.byKey(const ValueKey<String>('player-hud-quality')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('player-drawer')), findsOneWidget);

    final opensBefore = h.player.opens.length;
    final proxiesBefore = h.bridge.callCount('start_stream_proxy');
    await tester.tap(find.byKey(const ValueKey<String>('player-quality-720')));
    await tester.pumpAndSettle();

    expect(h.bridge.callCount('start_stream_proxy'), proxiesBefore + 1);
    expect(
      h.bridge.callsTo('start_stream_proxy').last.args['maxQuality'],
      720,
    );
    expect(h.player.opens.length, opensBefore + 1);
    expect(h.player.opens.last.startAt, const Duration(seconds: 42));
    expect(h.player.speeds.last, 1.0);
    expect(h.player.current.state, PlayerLifecycle.playing);
  });

  testWidgets('rotation_change_preserves_position_and_play_state', (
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
        position: Duration(seconds: 42),
        duration: Duration(seconds: 100),
      ),
    );
    await tester.pumpAndSettle();

    await h.press(tester, LogicalKeyboardKey.contextMenu);
    await tester.tap(find.byKey(const ValueKey<String>('player-hud-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('player-rotation-90')));
    await tester.pumpAndSettle();

    expect(h.player.rotations, contains(90));
    expect(h.player.current.position, const Duration(seconds: 42));
    expect(h.player.current.state, PlayerLifecycle.playing);
    expect(find.byKey(const ValueKey<String>('player-surface-90')), findsOneWidget);
  });

  testWidgets('inline_episode_tray_expands_and_back_dismisses_layer_by_layer', (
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
        position: Duration(seconds: 8),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    await h.press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.byKey(_hud), findsOneWidget);
    expect(find.byKey(_tray), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('player-hud-episodes')));
    await tester.pumpAndSettle();
    expect(find.byKey(_tray), findsOneWidget);

    // First BACK only collapses the tray.
    await h.press(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(_tray), findsNothing);
    expect(find.byKey(_hud), findsOneWidget);

    // Second BACK hides the HUD.
    await h.press(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(_hud), findsNothing);
  });

  testWidgets('persistent_progress_strip_is_non_focusable_and_hidden_when_hud_open', (
    WidgetTester tester,
  ) async {
    final h = TestHarness(
      preferences: <String, Object>{'persistent_progress_strip': true},
    );
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 15),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(_hud), findsNothing);
    expect(find.byKey(_strip), findsOneWidget);

    final ignore = tester.widget<IgnorePointer>(
      find.descendant(of: find.byKey(_strip), matching: find.byType(IgnorePointer)).first,
    );
    expect(ignore.ignoring, isTrue);
    expect(
      find.descendant(of: find.byKey(_strip), matching: find.byType(ExcludeFocus)),
      findsOneWidget,
    );

    await h.press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.byKey(_hud), findsOneWidget);
    expect(find.byKey(_strip), findsNothing);
  });
}
