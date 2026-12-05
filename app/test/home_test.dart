// SPDX-License-Identifier: GPL-3.0-only
// Home carousel widget tests: paging, resume, synopsis and dispose safety.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/features/home/home_controller.dart';
import 'package:redfruit_tv/features/home/home_screen.dart';
import 'package:redfruit_tv/l10n/app_localizations.dart';

import 'support/harness.dart';

/// Counts checkpoint writes so a recursive save cannot hide behind an upsert.
class _CountingDatabase extends AppDatabase {
  _CountingDatabase() : super.memory();

  int saveCount = 0;

  @override
  Future<void> saveHistory({
    required String seriesId,
    required String title,
    required String coverUrl,
    required String episodeId,
    required int episodeIndex,
    required int positionMs,
    required int durationMs,
    int totalEpisodes = 0,
    int? updatedAtMs,
  }) {
    saveCount += 1;
    return super.saveHistory(
      seriesId: seriesId,
      title: title,
      coverUrl: coverUrl,
      episodeId: episodeId,
      episodeIndex: episodeIndex,
      positionMs: positionMs,
      durationMs: durationMs,
      totalEpisodes: totalEpisodes,
      updatedAtMs: updatedAtMs,
    );
  }
}

/// The location the screen asked the router to show.
///
/// The harness router only declares one- and two-segment routes, so a
/// `/player/:seriesId/:episodeId` target is read back from the router itself.
Uri _requestedLocation(WidgetTester tester, TestHarness harness) {
  final captured = harness.lastLocation;
  if (captured != null && captured.path.startsWith('/player')) {
    return captured;
  }
  final element = tester.element(find.byType(Navigator).first);
  return GoRouter.of(element).routerDelegate.currentConfiguration.uri;
}

void main() {
  testWidgets('home_renders_carousel_and_right_key_switches_drama', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    expect(find.text('Fake Drama One'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('home-hero')), findsOneWidget);

    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.advance(tester, const Duration(milliseconds: 50));

    expect(find.text('Fake Drama Two'), findsOneWidget);
    expect(find.text('Fake Drama One'), findsNothing);
    expect(find.byKey(const ValueKey<String>('home-hero')), findsOneWidget);
    expect(tester.binding.focusManager.primaryFocus?.debugLabel, 'home-hero');
  });

  testWidgets('home_dpad_down_refreshes_batch_and_keeps_hero_focus', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    expect(find.text('Fake Drama One'), findsOneWidget);

    // An active preview is playing when Down is pressed.
    harness.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 3),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pump();
    final pausesBefore = harness.player.pauseCount;

    // The engine answers the refresh with a brand-new page-1 batch.
    const freshBatch = <SeriesCardDto>[
      SeriesCardDto(
        id: 'fresh-1',
        title: 'Fresh Drama A',
        coverUrl: 'https://cdn.test/fresh-a.jpg',
        badge: '8 ep',
        tags: <String>[],
        episodeCount: 8,
        firstEpisodeId: 'fresh-1-e1',
        upcoming: false,
      ),
      SeriesCardDto(
        id: 'fresh-2',
        title: 'Fresh Drama B',
        coverUrl: 'https://cdn.test/fresh-b.jpg',
        badge: '12 ep',
        tags: <String>[],
        episodeCount: 12,
        firstEpisodeId: 'fresh-2-e1',
        upcoming: false,
      ),
    ];
    harness.bridge.respond(
      'home_feed',
      CatalogPageDto(
        items: List<SeriesCardDto>.of(freshBatch),
        page: 1,
        hasMore: false,
      ),
    );

    await harness.press(tester, LogicalKeyboardKey.arrowDown);
    await harness.advance(tester, const Duration(milliseconds: 50));

    // The outgoing preview was paused and a fresh page 1 was fetched.
    expect(harness.player.pauseCount, greaterThan(pausesBefore));
    expect(harness.bridge.callCount('home_feed'), 2);
    final refreshCall = harness.bridge.callsTo('home_feed').last;
    expect(refreshCall.args['page'], 1);

    // The carousel now starts at the new batch's first drama…
    expect(find.text('Fresh Drama A'), findsOneWidget);
    expect(find.text('Fake Drama One'), findsNothing);
    // …and focus stayed on the hero card throughout.
    expect(find.byKey(const ValueKey<String>('home-hero')), findsOneWidget);
    expect(tester.binding.focusManager.primaryFocus?.debugLabel, 'home-hero');
  });

  testWidgets('home_refresh_shows_loading_banner_until_next_batch_arrives', (
    tester,
  ) async {
    final harness = TestHarness();
    // Reduced motion keeps the banner's icon static, so `pumpAndSettle`
    // never waits on an infinitely spinning progress indicator.
    await harness.pump(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: const HomeScreen(),
        ),
      ),
    );

    const bannerKey = ValueKey<String>('home-refresh-loading');
    expect(find.byKey(bannerKey), findsNothing);

    // Hold the refresh response so the loading state is observable.
    const freshBatch = <SeriesCardDto>[
      SeriesCardDto(
        id: 'fresh-banner-1',
        title: 'Fresh Banner Drama',
        coverUrl: 'https://cdn.test/fresh-banner.jpg',
        badge: '8 ep',
        tags: <String>[],
        episodeCount: 8,
        firstEpisodeId: 'fresh-banner-1-e1',
        upcoming: false,
      ),
    ];
    harness.bridge.respond(
      'home_feed',
      CatalogPageDto(
        items: List<SeriesCardDto>.of(freshBatch),
        page: 1,
        hasMore: false,
      ),
    );
    harness.bridge.delays['home_feed'] = const Duration(seconds: 2);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();

    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.byKey(bannerKey), findsOneWidget);
    expect(find.text(l10n.homeLoadingNextBatch), findsOneWidget);
    // The hero stays mounted and focused while the batch is in flight.
    expect(find.byKey(const ValueKey<String>('home-hero')), findsOneWidget);
    expect(tester.binding.focusManager.primaryFocus?.debugLabel, 'home-hero');

    // Complete the delayed refresh response.
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(find.byKey(bannerKey), findsNothing);
    expect(find.text('Fresh Banner Drama'), findsOneWidget);
    expect(find.text('Fake Drama One'), findsNothing);
    expect(find.byKey(const ValueKey<String>('home-hero')), findsOneWidget);
    expect(tester.binding.focusManager.primaryFocus?.debugLabel, 'home-hero');
  });

  testWidgets(
    'home_keeps_poster_during_buffering_and_shows_video_when_playing',
    (tester) async {
      final harness = TestHarness();
      await harness.pump(tester, const HomeScreen());
      const surfaceKey = ValueKey<String>('fake-video-surface');

      // The cold-start preview was opened; the fake player reports loading, so
      // the poster is still mounted and no live surface is shown.
      expect(find.byKey(surfaceKey), findsNothing);

      // Buffering: poster stays visible, no video surface.
      harness.player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.buffering,
          position: Duration.zero,
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pump();
      expect(find.byKey(surfaceKey), findsNothing);

      // Playing: the live preview surface replaces the poster.
      harness.player.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.playing,
          position: Duration(seconds: 1),
          duration: Duration(seconds: 60),
        ),
      );
      await tester.pump();
      expect(find.byKey(surfaceKey), findsOneWidget);
    },
  );

  testWidgets(
    'home_switch_pauses_outgoing_and_suppresses_blur_during_loading',
    (tester) async {
      final harness = TestHarness();
      await harness.pump(tester, const HomeScreen());

      harness.player.emit(const PlayerSnapshot(state: PlayerLifecycle.playing));
      await tester.pump();
      expect(harness.container.read(videoPlayingProvider), isTrue);
      expect(find.byType(BackdropFilter), findsNothing);

      final pausesBefore = harness.player.pauseCount;
      await harness.press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump();

      expect(harness.player.pauseCount, greaterThan(pausesBefore));
      expect(harness.container.read(videoPlayingProvider), isTrue);
      expect(find.byType(BackdropFilter), findsNothing);
    },
  );

  testWidgets('home_does_not_write_history_before_playback_ready', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    harness.player.emit(const PlayerSnapshot(state: PlayerLifecycle.loading));
    await tester.pump();
    await harness.advance(tester, const Duration(seconds: 6));

    expect(await harness.database.history(), isEmpty);
  });

  testWidgets('home_resumes_saved_episode_and_position', (tester) async {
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

    await harness.pump(tester, const HomeScreen());

    expect(harness.player.opens, hasLength(1));
    expect(
      harness.player.opens.single.startAt,
      const Duration(milliseconds: 42000),
    );
    expect(find.byKey(const ValueKey<String>('home-synopsis')), findsOneWidget);

    // OK on the hero goes straight to fullscreen playback at the resume point.
    await harness.press(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final location = _requestedLocation(tester, harness);
    expect(location.path, '/player/s1/s1-e2');
    expect(location.queryParameters['startMs'], '42000');
  });

  testWidgets('home_synopsis_stays_visible_while_preview_is_playing', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    // The inline preview is genuinely open (autoplay on by default), so this
    // test is about the playing state, not about a poster that never started.
    expect(
      harness.container.read(homeControllerProvider).previewOpened,
      isTrue,
    );
    expect(harness.player.opens, isNotEmpty);

    harness.player.emit(const PlayerSnapshot(state: PlayerLifecycle.playing));
    await tester.pumpAndSettle();
    expect(
      harness.container.read(homeControllerProvider).playerState,
      PlayerLifecycle.playing,
    );

    final synopsisFinder = find.byKey(const ValueKey<String>('home-synopsis'));
    expect(synopsisFinder, findsOneWidget);
    final synopsis = tester.widget<Text>(synopsisFinder);
    expect(synopsis.data, isNotEmpty);
    expect(synopsis.data, 'The first fake drama.');
    expect(synopsis.style?.color?.a, 1.0);

    // The old behaviour faded the synopsis out while the preview played. Assert
    // no fade wrapper was reintroduced between the Home screen and the text.
    final fadeWrapperInsideHome = find.descendant(
      of: find.byType(HomeScreen),
      matching: find.byWidgetPredicate(
        (Widget widget) =>
            widget is FadeTransition || widget is AnimatedOpacity,
      ),
    );
    expect(
      find.ancestor(of: synopsisFinder, matching: fadeWrapperInsideHome),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('home_dispose_after_a_playing_preview_writes_no_history', (
    tester,
  ) async {
    final database = _CountingDatabase();
    final harness = TestHarness(database: database);
    await harness.pump(tester, const HomeScreen());

    harness.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 12),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pump();
    await harness.advance(tester, const Duration(seconds: 6));

    await harness.show(tester, const SizedBox.shrink());
    await harness.advance(tester, const Duration(seconds: 8));

    // A preview that was playing before dispose must never leave a row behind.
    expect(database.saveCount, 0);
    expect(await database.history(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('home_browsing_never_writes_history', (tester) async {
    final database = _CountingDatabase();
    final harness = TestHarness(database: database);
    await harness.pump(tester, const HomeScreen());

    // The autoplay preview reports a real position, which is every condition
    // the old checkpoint path needed to persist a row.
    const playing = PlayerSnapshot(
      state: PlayerLifecycle.playing,
      position: Duration(seconds: 12),
      duration: Duration(seconds: 60),
    );
    harness.player.emit(playing);
    await tester.pump();
    await harness.advance(tester, const Duration(seconds: 6));

    // Switching dramas twice used to checkpoint each outgoing drama.
    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    harness.player.emit(playing);
    await tester.pump();
    await harness.advance(tester, const Duration(seconds: 6));

    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    harness.player.emit(playing);
    await tester.pump();
    await harness.advance(tester, const Duration(seconds: 6));

    // A feed refresh checkpointed the focused drama too.
    await harness.press(tester, LogicalKeyboardKey.arrowDown);
    harness.player.emit(playing);
    await tester.pump();
    await harness.advance(tester, const Duration(seconds: 6));

    // Disposing used to write the final checkpoint.
    await harness.show(tester, const SizedBox.shrink());
    await harness.advance(tester, const Duration(seconds: 8));

    expect(database.saveCount, 0);
    expect(await database.history(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('home_completed_auto_next_writes_no_history', (tester) async {
    final database = _CountingDatabase();
    final harness = TestHarness(database: database);
    await harness.pump(tester, const HomeScreen());

    final opensBefore = harness.player.opens.length;
    // End of the first preview: auto-next must still chain episode 2…
    harness.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.completed,
        position: Duration(seconds: 60),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      harness.bridge.callsTo('start_stream_proxy').last.args['videoId'],
      's1-e2',
    );
    expect(harness.player.opens.length, greaterThan(opensBefore));

    // …while the completion still records nothing.
    expect(database.saveCount, 0);
    expect(await database.history(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('home_detach_pauses_active_playback', (tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());
    harness.player.emit(const PlayerSnapshot(state: PlayerLifecycle.playing));
    await tester.pump();

    final pausesBefore = harness.player.pauseCount;
    await harness.show(tester, const SizedBox.shrink());
    expect(harness.player.pauseCount, greaterThan(pausesBefore));
  });

  testWidgets('home_left_right_debounces_stream_start_and_prewarms_neighbors', (
    tester,
  ) async {
    final harness = TestHarness();
    harness.bridge.respond(
      'home_feed',
      CatalogPageDto(
        items: <SeriesCardDto>[
          const SeriesCardDto(
            id: 's1',
            title: 'Drama 1',
            coverUrl: 'https://cdn.test/1.jpg',
            badge: '10 ep',
            tags: <String>[],
            episodeCount: 10,
            firstEpisodeId: 'ep-1',
            upcoming: false,
          ),
          const SeriesCardDto(
            id: 's2',
            title: 'Drama 2',
            coverUrl: 'https://cdn.test/2.jpg',
            badge: '10 ep',
            tags: <String>[],
            episodeCount: 10,
            firstEpisodeId: 'ep-2',
            upcoming: false,
          ),
          const SeriesCardDto(
            id: 's3',
            title: 'Drama 3',
            coverUrl: 'https://cdn.test/3.jpg',
            badge: '10 ep',
            tags: <String>[],
            episodeCount: 10,
            firstEpisodeId: 'ep-3',
            upcoming: false,
          ),
          const SeriesCardDto(
            id: 's4',
            title: 'Drama 4',
            coverUrl: 'https://cdn.test/4.jpg',
            badge: '10 ep',
            tags: <String>[],
            episodeCount: 10,
            firstEpisodeId: 'ep-4',
            upcoming: false,
          ),
        ],
        page: 1,
        hasMore: false,
      ),
    );
    await harness.pump(tester, const HomeScreen());

    final initialStarts = harness.bridge.callCount('start_stream_proxy');
    expect(initialStarts, 1);

    // Two rapid RIGHT presses within <250ms skip ep-2 without starting its stream.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 50));
    expect(harness.bridge.callCount('start_stream_proxy'), initialStarts);

    // Settling past 250ms starts only ep-3; the 400ms dwell batch-preloads
    // ep-4 and ep-2.
    await harness.advance(tester, const Duration(milliseconds: 450));
    final starts = harness.bridge.callsTo('start_stream_proxy').toList();
    expect(starts.map((c) => c.args['videoId']), <Object?>['ep-1', 'ep-3']);
    // The muted hero preview caps decode height at 720p so the 32-bit TV
    // decoder does not drop frames on 1080p sources.
    expect(starts.first.args['maxHeight'], 720);

    // Each settled dwell fires one batch wave; the final one covers both
    // adjacent dramas' first episodes (next first, then previous).
    final preloads = harness.bridge.callsTo('preload_streams_proxy').toList();
    expect(preloads, isNotEmpty);
    expect(preloads.last.args['videoIds'], <String>['ep-4', 'ep-2']);
    expect(preloads.last.args['maxHeight'], 720);
  });

  testWidgets('home_detaches_when_player_pushed_and_reattaches_when_popped', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    harness.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 10),
        duration: Duration(seconds: 60),
      ),
    );
    await tester.pump();

    // OK on the hero pushes /player/... directly.
    await harness.press(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final targetFinder = find.byKey(
      const ValueKey<String>('navigation-target'),
    );
    expect(targetFinder, findsOneWidget);
    expect(_requestedLocation(tester, harness).path, '/player/s1/s1-e1');

    final startsWhileCovered = harness.bridge.callCount('start_stream_proxy');
    final opensWhileCovered = harness.player.opens.length;

    // Emitting completed on the shared player while covered must NOT cause
    // HomeController to resolve or open a preview episode.
    harness.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.completed,
        position: Duration(seconds: 60),
        duration: Duration(seconds: 60),
      ),
    );
    await harness.advance(tester, const Duration(milliseconds: 500));

    expect(harness.bridge.callCount('start_stream_proxy'), startsWhileCovered);
    expect(harness.player.opens.length, opensWhileCovered);

    // Popping back to Home re-attaches HomeController and resumes preview.
    GoRouter.of(tester.element(targetFinder)).pop();
    await tester.pumpAndSettle();
    await harness.advance(tester, const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey<String>('home-hero')), findsOneWidget);
    expect(
      harness.bridge.callCount('start_stream_proxy'),
      greaterThan(startsWhileCovered),
    );
    expect(harness.player.opens.length, greaterThan(opensWhileCovered));

    harness.player.emit(const PlayerSnapshot(state: PlayerLifecycle.playing));
    await tester.pump();
    expect(
      harness.container.read(homeControllerProvider).playerState,
      PlayerLifecycle.playing,
    );
  });

  testWidgets('home_long_press_favorites_and_shows_toast', (tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    await tester.longPress(find.byKey(const ValueKey<String>('home-hero')));
    await tester.pumpAndSettle();

    final rows = await harness.database.favorites();
    expect(rows.single.seriesId, 's1');

    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(
      find.text(l10n.homeFavoritedToast('Fake Drama One')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('home-favorite-toast')),
      findsOneWidget,
    );
    // The long-press must not also fire the tap navigation.
    expect(harness.navigatedTo('/player/s1/s1-e1'), isFalse);

    // Toast auto-dismisses without leaving a pending timer behind.
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('home-favorite-toast')),
      findsNothing,
    );
  });

  testWidgets('home_context_menu_toggles_without_navigating', (tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    await harness.press(tester, LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();

    final rows = await harness.database.favorites();
    expect(rows.single.seriesId, 's1');
    expect(harness.navigations, isEmpty);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });

  testWidgets('home_holding_select_toggles_and_does_not_navigate', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    // Releasing the held key must not turn the hold into a normal OK press.
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final rows = await harness.database.favorites();
    expect(rows.single.seriesId, 's1');
    expect(harness.navigatedTo('/player/s1/s1-e1'), isFalse);
    expect(harness.navigations, isEmpty);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });

  testWidgets('home_short_select_still_navigates', (tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    await harness.press(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(harness.lastPath, '/player/s1/s1-e1');
    expect(await harness.database.favorites(), isEmpty);
  });

  testWidgets('home_second_toggle_removes_the_favorite_row', (tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    await tester.longPress(find.byKey(const ValueKey<String>('home-hero')));
    await tester.pumpAndSettle();
    expect(await harness.database.favorites(), hasLength(1));

    await tester.longPress(find.byKey(const ValueKey<String>('home-hero')));
    await tester.pumpAndSettle();
    expect(await harness.database.favorites(), isEmpty);

    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(
      find.text(l10n.homeUnfavoritedToast('Fake Drama One')),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });

  testWidgets('home_signed_out_favorite_makes_no_cloud_call', (tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    await tester.longPress(find.byKey(const ValueKey<String>('home-hero')));
    await tester.pumpAndSettle();

    expect((await harness.database.favorites()).single.seriesId, 's1');
    expect(harness.bridge.callsTo('set_cloud_favorite'), isEmpty);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });

  testWidgets('home_favorited_heart_pill_appears', (tester) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    expect(find.byIcon(Icons.favorite_rounded), findsNothing);

    await tester.longPress(find.byKey(const ValueKey<String>('home-hero')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);

    // The pill survives after the transient toast has faded.
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
  });
}
