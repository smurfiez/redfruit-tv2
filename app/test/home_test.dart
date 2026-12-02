// SPDX-License-Identifier: GPL-3.0-only
// Home carousel widget tests: paging, resume, related works and dispose safety.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/features/home/home_action_capsule.dart';
import 'package:redfruit_tv/features/home/home_screen.dart';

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

HomeActionButton _relatedButton(WidgetTester tester) =>
    tester.widget<HomeActionButton>(
      find.byKey(const ValueKey<String>('home-action-related')),
    );

void main() {
  testWidgets('home_renders_carousel_and_right_key_switches_drama', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    expect(find.text('Fake Drama One'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('home-hero')),
      findsOneWidget,
    );

    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.advance(tester, const Duration(milliseconds: 50));

    expect(find.text('Fake Drama Two'), findsOneWidget);
    expect(find.text('Fake Drama One'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('home-hero')),
      findsOneWidget,
    );
    expect(
      tester.binding.focusManager.primaryFocus?.debugLabel,
      'home-hero',
    );
  });

  testWidgets('home_switch_pauses_outgoing_and_suppresses_blur_during_loading', (
    tester,
  ) async {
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
  });

  testWidgets('home_does_not_write_history_before_playback_ready', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const HomeScreen());

    harness.player.emit(
      const PlayerSnapshot(state: PlayerLifecycle.loading),
    );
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

    expect(find.text('Continue Ep 2'), findsOneWidget);
    expect(harness.player.opens, hasLength(1));
    expect(
      harness.player.opens.single.startAt,
      const Duration(milliseconds: 42000),
    );

    // DOWN moves focus into the capsule, OK fires the primary pill.
    await harness.press(tester, LogicalKeyboardKey.arrowDown);
    await harness.press(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final location = _requestedLocation(tester, harness);
    expect(location.path, '/player/s1/s1-e2');
    expect(location.queryParameters['startMs'], '42000');
  });

  testWidgets('home_related_works_distinguishes_zero_from_retryable_error', (
    tester,
  ) async {
    final harness = TestHarness();
    harness.bridge.respond('related_works', <RelatedWorkDto>[]);
    await harness.pump(tester, const HomeScreen());
    await harness.advance(tester, const Duration(milliseconds: 500));

    expect(find.text('Related (0)'), findsOneWidget);
    expect(_relatedButton(tester).onSelect, isNull);

    harness.bridge.failWith('related_works');
    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.advance(tester, const Duration(milliseconds: 500));

    expect(find.text('Related (0)'), findsOneWidget);
    final retryButton = _relatedButton(tester);
    expect(retryButton.onSelect, isNotNull);
    expect(retryButton.retry, isTrue);

    final before = harness.bridge.callCount('related_works');
    await harness.press(tester, LogicalKeyboardKey.arrowDown);
    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.press(tester, LogicalKeyboardKey.select);
    await harness.advance(tester, const Duration(milliseconds: 50));

    expect(harness.bridge.callCount('related_works'), before + 1);
  });

  testWidgets('home_dispose_is_non_reentrant', (tester) async {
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

    final beforeDispose = database.saveCount;
    expect(beforeDispose, greaterThan(0));

    await harness.show(tester, const SizedBox.shrink());
    final afterDispose = database.saveCount;
    expect(afterDispose, greaterThanOrEqualTo(beforeDispose));

    await harness.advance(tester, const Duration(seconds: 8));

    expect(database.saveCount, afterDispose);
    expect(tester.takeException(), isNull);
    expect((await harness.database.history()).length, 1);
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

    // Settling past 250ms starts only ep-3; 400ms dwell prewarms ep-4 and ep-2.
    await harness.advance(tester, const Duration(milliseconds: 450));
    final starts = harness.bridge.callsTo('start_stream_proxy').toList();
    expect(starts.map((c) => c.args['videoId']), <Object?>['ep-1', 'ep-3']);

    final prewarms = harness.bridge
        .callsTo('prewarm_stream_proxy')
        .map((c) => c.args['videoId'])
        .toList();
    expect(prewarms, containsAll(<String>['ep-4', 'ep-2']));
  });
}
