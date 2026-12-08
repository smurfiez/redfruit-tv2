// SPDX-License-Identifier: GPL-3.0-only
// Fullscreen player: remote-key map, HUD layers, quality and rotation.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/core/session.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/data/settings_store.dart' show SettingsPersistence;
import 'package:redfruit_tv/design/theme_tokens.dart';
import 'package:redfruit_tv/features/player/player_screen.dart';
import 'package:redfruit_tv/features/player/player_viewmodel.dart';

import 'support/harness.dart';

class _StaleCompletionPlayerController extends FakePlayerController {
  @override
  Future<void> setSpeed(double rate) async {
    await super.setSpeed(rate);
    emit(current);
  }

  @override
  Future<void> setRotationDegrees(int degrees) async {
    await super.setRotationDegrees(degrees);
    emit(current);
  }

  @override
  Future<void> setAspectMode(AspectMode mode) async {
    await super.setAspectMode(mode);
    emit(current);
  }
}

const ValueKey<String> _hud = ValueKey<String>('player-hud');
const ValueKey<String> _tray = ValueKey<String>('player-episode-tray');
const ValueKey<String> _strip = ValueKey<String>('player-progress-strip');

/// A fake player whose open() leaves the lifecycle in `loading`, modelling the
/// window between `player.open()` and the decoder's first rendered frame.
class _NeverRenderingPlayerController extends FakePlayerController {
  @override
  Future<void> open(
    String url, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) async {
    opens.add((url: url, startAt: startAt, autoPlay: autoPlay));
    emit(
      current.copyWith(
        state: PlayerLifecycle.loading,
        position: startAt,
        clearError: true,
      ),
    );
  }

  @override
  Future<void> play() async {}
}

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

  testWidgets('video_layer_masks_surface_while_player_is_loading_or_idle', (
    tester,
  ) async {
    // A player that stays in `loading` after open: the startup window before
    // the decoder renders anything must not paint the surface.
    final h = TestHarness(
      player: _NeverRenderingPlayerController(),
    );
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    const surfaceKey = ValueKey<String>('fake-video-surface');

    // Startup: proxy resolved and player opened, still loading — masked.
    expect(find.byKey(surfaceKey), findsNothing);

    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration.zero,
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(surfaceKey), findsOneWidget);

    h.player.emit(const PlayerSnapshot(state: PlayerLifecycle.idle));
    await tester.pumpAndSettle();
    expect(find.byKey(surfaceKey), findsNothing);
  });

  testWidgets('poster_backdrop_fills_the_pillarbox_only_for_portrait_video', (    tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    const backdrop = ValueKey<String>('player-poster-backdrop');

    // Loading: the surface is masked, so the backdrop must stay away.
    expect(find.byKey(backdrop), findsNothing);

    // A 9:16 picture in a 16:9 viewport leaves bars; the cover fills them.
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 5),
        duration: Duration(seconds: 60),
        videoSize: Size(1080, 1920),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(backdrop), findsOneWidget);

    // Landscape content fills the viewport, so nothing is drawn behind it.
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 5),
        duration: Duration(seconds: 60),
        videoSize: Size(1920, 1080),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(backdrop), findsNothing);
  });

  testWidgets('hud_title_steps_below_the_performance_overlay_when_enabled', (
    WidgetTester tester,
  ) async {
    // The global frame-stats badge floats at (10, 10) above every route; the
    // HUD title starts at 24 dp, so it clears the badge only when told to.
    Future<double> titleTop({required bool overlay}) async {
      final h = TestHarness(
        preferences: <String, Object>{
          SettingsPersistence.showFpsCounterKey: overlay,
        },
      );
      await h.pump(
        tester,
        const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
      );
      h.player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: 5),
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pumpAndSettle();
      await h.press(tester, LogicalKeyboardKey.contextMenu);
      expect(find.byKey(_hud), findsOneWidget);
      return tester.getTopLeft(find.text('Fake Drama One')).dy;
    }

    final double plainTop = await titleTop(overlay: false);
    expect(plainTop, 24);
    expect(await titleTop(overlay: true), plainTop + 26);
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
      expect(
        find.byKey(const ValueKey<String>('player-seek-badge')),
        findsOneWidget,
      );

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
    expect(h.bridge.callsTo('start_stream_proxy').last.args['maxQuality'], 720);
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
    expect(
      find.byKey(const ValueKey<String>('player-surface-90')),
      findsOneWidget,
    );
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

  testWidgets(
    'persistent_progress_strip_is_non_focusable_and_hidden_when_hud_open',
    (WidgetTester tester) async {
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
        find
            .descendant(
              of: find.byKey(_strip),
              matching: find.byType(IgnorePointer),
            )
            .first,
      );
      expect(ignore.ignoring, isTrue);
      expect(
        find.descendant(
          of: find.byKey(_strip),
          matching: find.byType(ExcludeFocus),
        ),
        findsOneWidget,
      );

      await h.press(tester, LogicalKeyboardKey.contextMenu);
      expect(find.byKey(_hud), findsOneWidget);
      expect(find.byKey(_strip), findsNothing);
    },
  );

  testWidgets(
    'dpad_opens_drawer_moves_focus_inside_switches_to_danmaku_tab_and_restores_focus_on_back',
    (WidgetTester tester) async {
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

      // MENU opens the HUD focused on the Play button.
      await h.press(tester, LogicalKeyboardKey.contextMenu);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player-hud-play');

      // RIGHT walks the button row to More Settings, OK opens the drawer.
      for (var i = 0; i < 6; i++) {
        await h.press(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'player-hud-settings',
      );
      await h.press(tester, LogicalKeyboardKey.select);
      expect(
        find.byKey(const ValueKey<String>('player-drawer')),
        findsOneWidget,
      );
      expect(
        FocusManager.instance.primaryFocus?.nearestScope?.debugLabel,
        'player-drawer-scope',
      );

      // RIGHT lands on the danmaku tab pill; OK switches tabs in place.
      await h.press(tester, LogicalKeyboardKey.arrowRight);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'player-drawer-tab-danmaku',
      );
      await h.press(tester, LogicalKeyboardKey.select);
      expect(
        find.byKey(const ValueKey<String>('player-danmaku-enabled')),
        findsOneWidget,
      );

      // BACK closes the drawer and restores the HUD button that opened it.
      await h.press(tester, LogicalKeyboardKey.escape);
      expect(find.byKey(const ValueKey<String>('player-drawer')), findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'player-hud-settings',
      );
    },
  );

  testWidgets(
    'dpad_opens_comments_drawer_and_restores_focus_to_comments_button_on_back',
    (WidgetTester tester) async {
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

      // MENU opens the HUD focused on Play.
      await h.press(tester, LogicalKeyboardKey.contextMenu);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player-hud-play');

      // Walk RIGHT to Comments (5 steps from Play), then open the drawer.
      for (var i = 0; i < 5; i++) {
        await h.press(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'player-hud-comments',
      );
      await h.press(tester, LogicalKeyboardKey.select);
      expect(
        find.byKey(const ValueKey<String>('player-drawer')),
        findsOneWidget,
      );
      expect(
        FocusManager.instance.primaryFocus?.nearestScope?.debugLabel,
        'player-drawer-scope',
      );

      // BACK closes the drawer and restores focus specifically to Comments,
      // not Play.
      await h.press(tester, LogicalKeyboardKey.escape);
      expect(find.byKey(const ValueKey<String>('player-drawer')), findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'player-hud-comments',
      );
    },
  );

  testWidgets('dpad_opens_episode_tray_and_focuses_current_episode', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's3', episodeId: 's3-e2'),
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
    await h.press(tester, LogicalKeyboardKey.arrowRight);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'player-hud-episodes',
    );
    await h.press(tester, LogicalKeyboardKey.select);
    expect(find.byKey(_tray), findsOneWidget);
    // The currently playing episode (number 2) owns the focus.
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'player-episode-cell-2',
    );
    expect(
      FocusManager.instance.primaryFocus?.nearestScope?.debugLabel,
      'player-tray-scope',
    );

    // BACK collapses the tray and restores the Episodes button.
    await h.press(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(_tray), findsNothing);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'player-hud-episodes',
    );
  });

  testWidgets(
    'hud_auto_hides_after_inactivity_while_playing_and_stays_open_while_paused',
    (WidgetTester tester) async {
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

      // MENU opens the HUD; 5 s of inactivity while playing hides it.
      await h.press(tester, LogicalKeyboardKey.contextMenu);
      expect(find.byKey(_hud), findsOneWidget);
      await h.advance(tester, const Duration(seconds: 6));
      expect(find.byKey(_hud), findsNothing);

      // Reopen, then pause: the HUD stays on screen past the inactivity window.
      await h.press(tester, LogicalKeyboardKey.contextMenu);
      expect(find.byKey(_hud), findsOneWidget);
      h.player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.paused,
          position: Duration(seconds: 8),
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pumpAndSettle();
      await h.advance(tester, const Duration(seconds: 6));
      expect(find.byKey(_hud), findsOneWidget);

      // Resuming restarts the inactivity countdown.
      h.player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: 9),
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pumpAndSettle();
      await h.advance(tester, const Duration(seconds: 6));
      expect(find.byKey(_hud), findsNothing);
    },
  );

  testWidgets('media_keys_control_playback_seek_and_episode_switching', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's3', episodeId: 's3-e2'),
    );
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 30),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    // playPause toggles without opening the HUD.
    await h.press(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(h.player.current.state, PlayerLifecycle.paused);
    await h.press(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(h.player.current.state, PlayerLifecycle.playing);

    // fastForward / rewind seek by ten seconds.
    await h.press(tester, LogicalKeyboardKey.mediaFastForward);
    expect(h.player.seeks.last, const Duration(seconds: 40));
    await h.press(tester, LogicalKeyboardKey.mediaRewind);
    expect(h.player.seeks.last, const Duration(seconds: 30));

    // Dedicated play / pause keys work as well.
    await h.press(tester, LogicalKeyboardKey.mediaPause);
    expect(h.player.current.state, PlayerLifecycle.paused);
    await h.press(tester, LogicalKeyboardKey.mediaPlay);
    expect(h.player.current.state, PlayerLifecycle.playing);

    // Track keys switch episodes and flash the episode banner.
    final before = h.bridge.callCount('start_stream_proxy');
    await h.press(tester, LogicalKeyboardKey.mediaTrackNext);
    expect(h.bridge.callCount('start_stream_proxy'), before + 1);
    expect(
      h.bridge.callsTo('start_stream_proxy').last.args['videoId'],
      's3-e3',
    );
    expect(
      find.byKey(const ValueKey<String>('player-episode-banner')),
      findsOneWidget,
    );
    await h.advance(tester, const Duration(seconds: 3));
    expect(
      find.byKey(const ValueKey<String>('player-episode-banner')),
      findsNothing,
    );

    // The long-press debouncer must not swallow the next track key, so let
    // the 450 ms cooldown elapse in real time first.
    await tester.runAsync<void>(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await h.press(tester, LogicalKeyboardKey.mediaTrackPrevious);
    expect(
      h.bridge.callsTo('start_stream_proxy').last.args['videoId'],
      's3-e2',
    );
  });

  testWidgets(
    'auto_next_advances_exactly_one_episode_even_with_stale_completed_snapshots',
    (WidgetTester tester) async {
      final bridge = FakeBridge(
        episodes: <String, List<EpisodeRefDto>>{
          ...FakeBridge.defaultEpisodes(),
          's3': const <EpisodeRefDto>[
            EpisodeRefDto(
              id: 's3-e1',
              number: 1,
              title: 'Episode 1',
              durationMs: 60000,
            ),
            EpisodeRefDto(
              id: 's3-e2',
              number: 2,
              title: 'Episode 2',
              durationMs: 60000,
            ),
            EpisodeRefDto(
              id: 's3-e3',
              number: 3,
              title: 'Episode 3',
              durationMs: 60000,
            ),
            EpisodeRefDto(
              id: 's3-e4',
              number: 4,
              title: 'Episode 4',
              durationMs: 60000,
            ),
          ],
        },
      );
      final player = _StaleCompletionPlayerController();
      final h = TestHarness(bridge: bridge, player: player);
      await h.pump(
        tester,
        const PlayerScreen(seriesId: 's3', episodeId: 's3-e2'),
      );

      player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: 30),
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pumpAndSettle();

      bridge.delays['start_stream_proxy'] = const Duration(milliseconds: 50);
      final startsBefore = bridge.callCount('start_stream_proxy');
      final opensBefore = player.opens.length;

      // Completing s3-e2 begins loading s3-e3.
      player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.completed,
          position: Duration(seconds: 60),
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pump();

      // Stale completed snapshots emitted before open() completes must be
      // ignored and must not cascade into s3-e4.
      player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.completed,
          position: Duration(seconds: 60),
          duration: Duration(seconds: 60),
        ),
      );
      await h.advance(tester, const Duration(milliseconds: 100));

      expect(bridge.callCount('start_stream_proxy'), startsBefore + 1);
      expect(
        bridge.callsTo('start_stream_proxy').last.args['videoId'],
        's3-e3',
      );
      expect(player.opens.length, opensBefore + 1);
      expect(player.current.state, PlayerLifecycle.playing);
    },
  );

  testWidgets(
    'episode_tray_highlights_focused_cell_distinctly_from_unfocused_current_cell',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.pump(
        tester,
        const PlayerScreen(seriesId: 's3', episodeId: 's3-e2'),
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
      await h.press(tester, LogicalKeyboardKey.arrowRight);
      await h.press(tester, LogicalKeyboardKey.select);
      expect(find.byKey(_tray), findsOneWidget);

      final tokens = RedfruitTokens.ofPreset(AppThemePreset.midnight);
      final ep1Finder = find.byKey(const ValueKey<String>('player-episode-s3-e1'));
      final ep2Finder = find.byKey(const ValueKey<String>('player-episode-s3-e2'));

      // Initially episode 2 is both focused and current.
      final ep2ScaleFocused = tester.widget<AnimatedScale>(
        find.descendant(of: ep2Finder, matching: find.byType(AnimatedScale)),
      );
      expect(ep2ScaleFocused.scale, greaterThan(1.0));
      final ep2BoxFocused =
          tester
                  .widget<AnimatedContainer>(
                    find.descendant(
                      of: ep2Finder,
                      matching: find.byType(AnimatedContainer),
                    ),
                  )
                  .decoration!
              as BoxDecoration;
      expect(ep2BoxFocused.color, tokens.accent);
      expect(
        (ep2BoxFocused.border! as Border).top.color,
        RedfruitTokens.mediaHudLabel,
      );

      // Move focus to episode 1: episode 1 gets focused treatment, while
      // episode 2 keeps distinct tinted current-playing styling.
      await h.press(tester, LogicalKeyboardKey.arrowLeft);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'player-episode-cell-1',
      );

      final ep1ScaleFocused = tester.widget<AnimatedScale>(
        find.descendant(of: ep1Finder, matching: find.byType(AnimatedScale)),
      );
      expect(ep1ScaleFocused.scale, greaterThan(1.0));
      final ep1BoxFocused =
          tester
                  .widget<AnimatedContainer>(
                    find.descendant(
                      of: ep1Finder,
                      matching: find.byType(AnimatedContainer),
                    ),
                  )
                  .decoration!
              as BoxDecoration;
      expect(ep1BoxFocused.color, tokens.accent);
      expect(
        (ep1BoxFocused.border! as Border).top.color,
        RedfruitTokens.mediaHudLabel,
      );

      final ep2ScaleUnfocused = tester.widget<AnimatedScale>(
        find.descendant(of: ep2Finder, matching: find.byType(AnimatedScale)),
      );
      expect(ep2ScaleUnfocused.scale, 1.0);
      final ep2BoxUnfocused =
          tester
                  .widget<AnimatedContainer>(
                    find.descendant(
                      of: ep2Finder,
                      matching: find.byType(AnimatedContainer),
                    ),
                  )
                  .decoration!
              as BoxDecoration;
      expect(ep2BoxUnfocused.color, tokens.accent.withValues(alpha: 0.28));
      expect((ep2BoxUnfocused.border! as Border).top.color, tokens.accent);
    },
  );

  testWidgets('hud_favorite_button_toggles_local_and_cloud_favorite', (
    WidgetTester tester,
  ) async {
    final h = TestHarness(
      secureStore: InMemorySecureStore('cookie=fake-session'),
    );
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    // The HUD reads the live session, so restore it the way the app does once
    // the account keystore has been read.
    await h.container.read(sessionProvider.notifier).restore();
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 8),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    await h.press(tester, LogicalKeyboardKey.contextMenu);
    const ValueKey<String> favorite = ValueKey<String>('player-hud-favorite');
    expect(find.byKey(favorite), findsOneWidget);
    expect(find.text('Favorite'), findsOneWidget);

    await tester.tap(find.byKey(favorite));
    await tester.pumpAndSettle();

    final List<LocalFavorite> added = await h.database.favorites();
    expect(added.map((LocalFavorite row) => row.seriesId), contains('s1'));
    expect(h.bridge.callCount('set_cloud_favorite'), 1);
    expect(h.bridge.callsTo('set_cloud_favorite').last.args['seriesId'], 's1');
    expect(h.bridge.callsTo('set_cloud_favorite').last.args['add'], isTrue);
    expect(find.text('Remove Favorite'), findsOneWidget);

    // Toggling again removes the row locally and in the cloud.
    await tester.tap(find.byKey(favorite));
    await tester.pumpAndSettle();

    expect(await h.database.favorites(), isEmpty);
    expect(h.bridge.callCount('set_cloud_favorite'), 2);
    expect(h.bridge.callsTo('set_cloud_favorite').last.args['add'], isFalse);
    expect(find.text('Favorite'), findsOneWidget);
  });

  testWidgets('hud_related_button_opens_related_drawer_tab', (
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
    // Related is lazy: nothing is fetched until the tab is opened.
    expect(h.bridge.callCount('related_works'), 0);

    await tester.tap(find.byKey(const ValueKey<String>('player-hud-related')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('player-drawer')), findsOneWidget);
    expect(h.bridge.callCount('related_works'), 1);
    expect(h.bridge.callsTo('related_works').single.args['seriesId'], 's1');
    // The Related pane replaced Settings: its title and pill are on screen...
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('player-drawer')),
        matching: find.text('Related Seasons'),
      ),
      findsNWidgets(2),
    );
    // ...the siblings rendered, and the Settings pane is gone.
    expect(
      find.byKey(const ValueKey<String>('player-related-s2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('player-speed-1.0')),
      findsNothing,
    );
    // Focus was moved into the drawer's trap.
    expect(
      FocusManager.instance.primaryFocus?.nearestScope?.debugLabel,
      'player-drawer-scope',
    );

    // Activating a sibling leaves the player for its detail page.
    await tester.tap(find.byKey(const ValueKey<String>('player-related-s2')));
    await tester.pumpAndSettle();
    expect(h.lastPath, '/detail/s2');
  });

  testWidgets('hud_favorite_is_pre_toggled_from_the_local_drift_row', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.database.addFavorite(
      seriesId: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      episodeCount: 2,
    );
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

    expect(find.text('Remove Favorite'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    expect(h.bridge.callCount('set_cloud_favorite'), 0);
  });

  testWidgets('a_toggle_is_not_overwritten_by_a_slow_cloud_favorite_list', (
    WidgetTester tester,
  ) async {
    final SessionController session = SessionController(
      InMemorySecureStore('cookie=fake-session'),
    );
    await session.restore();
    final h = TestHarness(
      secureStore: InMemorySecureStore('cookie=fake-session'),
      extraOverrides: <Override>[
        sessionProvider.overrideWith((ref) => session),
      ],
    );
    // The cloud says "not a favourite" but answers long after the toggle.
    h.bridge.delays['cloud_favorites'] = const Duration(seconds: 30);
    h.bridge.respond('cloud_favorites', const <SeriesCardDto>[]);

    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );
    expect(h.bridge.callCount('cloud_favorites'), 1);

    // Pause first so the HUD cannot auto-hide during the long pump.
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.paused,
        position: Duration(seconds: 8),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();
    await h.press(tester, LogicalKeyboardKey.contextMenu);

    const ValueKey<String> favorite = ValueKey<String>('player-hud-favorite');
    await tester.tap(find.byKey(favorite));
    await tester.pumpAndSettle();
    expect(await h.database.favorites(), isNotEmpty);

    // The stale answer lands now; the user's toggle still wins.
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.text('Remove Favorite'), findsOneWidget);
    final List<LocalFavorite> rows = await h.database.favorites();
    expect(rows.map((LocalFavorite row) => row.seriesId), contains('s1'));
  });

  testWidgets(
    'fullscreen_preloads_next_episode_after_steady_playback_and_cancels_on_exit',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.pump(
        tester,
        const PlayerScreen(seriesId: 's3', episodeId: 's3-e1'),
      );
      h.player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: 8),
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pumpAndSettle();

      // Steady but not yet past the delay: nothing preloaded, and the
      // fullscreen player must never touch Home's header-only prewarm.
      expect(h.bridge.callCount('preload_streams_proxy'), 0);
      expect(h.bridge.callCount('prewarm_stream_proxy'), 0);

      await h.advance(tester, PlayerViewModel.prewarmDelay);

      expect(h.bridge.preloadedVideoIds, <String>['s3-e2', 's3-e3']);
      final preload = h.bridge.callsTo('preload_streams_proxy').single;
      expect(preload.args['videoIds'], <String>['s3-e2', 's3-e3']);
      expect(preload.args['maxQuality'], 1080);
      expect(preload.args['maxHeight'], 1080);

      // Leaving fullscreen stops the in-flight download.
      await h.show(tester, const SizedBox.shrink());
      expect(h.bridge.wasCalled('cancel_stream_preload'), isTrue);
      expect(h.bridge.cancelPreloadCount, greaterThanOrEqualTo(1));
    },
  );

  testWidgets('fullscreen_does_not_preload_past_last_episode', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's3', episodeId: 's3-e3'),
    );
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 8),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    await h.advance(
      tester,
      PlayerViewModel.prewarmDelay + const Duration(seconds: 1),
    );

    expect(h.bridge.callCount('preload_streams_proxy'), 0);
  });

  testWidgets(
    'quality_switch_cancels_and_repreloads_next_episode_at_new_quality',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.pump(
        tester,
        const PlayerScreen(seriesId: 's3', episodeId: 's3-e1'),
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
      await h.advance(tester, PlayerViewModel.prewarmDelay);
      expect(
        h.bridge.callsTo('preload_streams_proxy').single.args['maxQuality'],
        1080,
      );

      // Switch to 720 through the HUD drawer.
      await h.press(tester, LogicalKeyboardKey.contextMenu);
      await tester.tap(find.byKey(const ValueKey<String>('player-hud-quality')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('player-quality-720')));
      await tester.pumpAndSettle();

      // The 1080p download is now the wrong rendition: cancelled immediately.
      expect(h.bridge.wasCalled('cancel_stream_preload'), isTrue);

      // Once the new quality plays steadily for the delay again, the next
      // episode is preloaded at 720.
      await h.advance(tester, PlayerViewModel.prewarmDelay);

      final preloads = h.bridge.callsTo('preload_streams_proxy').toList();
      expect(preloads, hasLength(2));
      expect(preloads.last.args['videoIds'], <String>['s3-e2', 's3-e3']);
      expect(preloads.last.args['maxQuality'], 720);
    },
  );

  Finder errorButtonWithFocus(String key) {
    final FocusNode focus = FocusManager.instance.primaryFocus!;
    return find.ancestor(
      of: find.byElementPredicate(
        (Element element) => identical(element, focus.context),
      ),
      matching: find.byKey(ValueKey<String>(key)),
    );
  }

  testWidgets('error_card_focuses_retry_and_ok_triggers_retry', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    h.bridge.failWith(
      'start_stream_proxy',
      StateError('playback source answered HTTP 302 Found'),
    );
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );

    // The built-in one-shot retry also failed, so the card is up and the
    // focus moved off the root onto the Retry button.
    expect(h.bridge.callCount('start_stream_proxy'), 2);
    expect(
      find.byKey(const ValueKey<String>('player-error-card')),
      findsOneWidget,
    );
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'player-error-retry',
    );

    // Clear the injected failure: OK on Retry starts a fresh proxy resolve
    // and playback begins again.
    h.bridge.failures.remove('start_stream_proxy');
    final before = h.bridge.callCount('start_stream_proxy');
    await h.press(tester, LogicalKeyboardKey.select);

    expect(h.bridge.callCount('start_stream_proxy'), before + 1);
    expect(
      find.byKey(const ValueKey<String>('player-error-card')),
      findsNothing,
    );
    expect(h.player.opens.single.url, contains('fake-stream-1'));
  });

  testWidgets(
    'error_card_dpad_navigates_buttons_without_seeking_or_switching_episodes',
    (WidgetTester tester) async {
      final h = TestHarness();
      h.bridge.failWith(
        'start_stream_proxy',
        StateError('playback source answered HTTP 302 Found'),
      );
      await h.pump(
        tester,
        const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
      );
      final proxies = h.bridge.callCount('start_stream_proxy');

      // The button Wrap folds to two rows at the test surface, so the path is
      // Retry -> RIGHT -> Switch Quality -> DOWN -> Back to Episodes -> DOWN
      // -> Details. Every arrow must reach the focused button, never the
      // root handler's seek / episode-switch actions.
      await h.press(tester, LogicalKeyboardKey.arrowRight);
      expect(errorButtonWithFocus('player-error-quality'), findsOneWidget);
      await h.press(tester, LogicalKeyboardKey.arrowDown);
      expect(errorButtonWithFocus('player-error-episodes'), findsOneWidget);
      await h.press(tester, LogicalKeyboardKey.arrowDown);
      expect(
        errorButtonWithFocus('player-error-details-toggle'),
        findsOneWidget,
      );

      expect(h.player.seeks, isEmpty);
      expect(h.bridge.callCount('start_stream_proxy'), proxies);

      // OK on Details expands the diagnostics text.
      await h.press(tester, LogicalKeyboardKey.select);
      expect(
        find.byKey(const ValueKey<String>('player-error-details')),
        findsOneWidget,
      );
    },
  );

  testWidgets('error_card_back_to_episodes_opens_tray', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    h.bridge.failWith(
      'start_stream_proxy',
      StateError('playback source answered HTTP 302 Found'),
    );
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
    );

    // RIGHT walks to Switch Quality, DOWN to Back to Episodes, OK opens the
    // inline episode tray.
    await h.press(tester, LogicalKeyboardKey.arrowRight);
    await h.press(tester, LogicalKeyboardKey.arrowDown);
    expect(errorButtonWithFocus('player-error-episodes'), findsOneWidget);
    await h.press(tester, LogicalKeyboardKey.select);

    expect(
      find.byKey(const ValueKey<String>('player-error-card')),
      findsNothing,
    );
    expect(find.byKey(_tray), findsOneWidget);
  });

  testWidgets('error_card_keeps_focus_when_hud_auto_hides_on_inactivity', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's3', episodeId: 's3-e3'),
    );
    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 8),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    // MENU opens the HUD over live playback and arms the 5 s inactivity timer.
    await h.press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.byKey(_hud), findsOneWidget);

    // A fatal proxy failure lands inside that window (PREV TRACK is a media
    // key, not gated by the HUD, so it restarts the stream): the card takes
    // the focus while the HUD stays open and the timer keeps ticking.
    h.bridge.failWith(
      'start_stream_proxy',
      StateError('playback source answered HTTP 302 Found'),
    );
    await h.press(tester, LogicalKeyboardKey.mediaTrackPrevious);

    expect(
      find.byKey(const ValueKey<String>('player-error-card')),
      findsOneWidget,
    );
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'player-error-retry',
    );

    // The stale inactivity timer fires and hides the HUD underneath the
    // card: the error card must keep the focus.
    await h.advance(tester, const Duration(seconds: 6));

    expect(find.byKey(_hud), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('player-error-card')),
      findsOneWidget,
    );
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'player-error-retry',
    );
  });

  testWidgets('playing_episode_three_stores_episode_number_3', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await h.pump(
      tester,
      const PlayerScreen(seriesId: 's3', episodeId: 's3-e3'),
    );

    h.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 30),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    // Pausing forces a local save. The row must carry the 1-based display
    // number, so the library badge and the "resume episode" text agree.
    h.player.emit(h.player.current.copyWith(state: PlayerLifecycle.paused));
    await tester.pumpAndSettle();

    final rows = await h.database.history();
    expect(rows.single.episodeId, 's3-e3');
    expect(
      rows.single.episodeIndex,
      3,
      reason: 'local history stores the 1-based display episode number',
    );

    // The cloud wire format is unchanged: still 0-based, and not uploaded at
    // all while signed out.
    expect(h.bridge.uploadedProgress, isNull);
  });

  testWidgets(
    'save_progress_falls_back_to_the_index_when_the_episode_has_no_number',
    (WidgetTester tester) async {
      // The vendor can ship a row with neither `vid_index` nor `number`; the
      // engine defaults that row's number to 0 (catalog/detail.rs). A local
      // history row must still hold the 1-based display number.
      final FakeBridge bridge = FakeBridge(
        episodes: <String, List<EpisodeRefDto>>{
          ...FakeBridge.defaultEpisodes(),
          's3': const <EpisodeRefDto>[
            EpisodeRefDto(
              id: 's3-e1',
              number: 1,
              title: 'Episode 1',
              durationMs: 60000,
            ),
            EpisodeRefDto(
              id: 's3-e2',
              number: 2,
              title: 'Episode 2',
              durationMs: 60000,
            ),
            EpisodeRefDto(
              id: 's3-e3',
              number: 0,
              title: 'Episode 3',
              durationMs: 60000,
            ),
          ],
        },
      );
      final h = TestHarness(bridge: bridge);
      await h.pump(
        tester,
        const PlayerScreen(seriesId: 's3', episodeId: 's3-e3'),
      );

      h.player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: 30),
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pumpAndSettle();

      // Pausing forces the local write.
      h.player.emit(h.player.current.copyWith(state: PlayerLifecycle.paused));
      await tester.pumpAndSettle();

      final rows = await h.database.history();
      expect(rows.single.episodeId, 's3-e3');
      expect(
        rows.single.episodeIndex,
        3,
        reason: 'the position in the list supplies the display number when '
            'the episode carries none',
      );
    },
  );
}
