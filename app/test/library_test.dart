// SPDX-License-Identifier: GPL-3.0-only
// Library tabs: local Drift rows never mix with cloud rows. Signing in opens on
// the Account shelf, and history renders as poster cards.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/playback_target.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/features/library/library_controller.dart';
import 'package:redfruit_tv/features/library/library_screen.dart';

import 'support/harness.dart';

/// Number of cloud-history poster cards currently mounted.
int _cloudHistoryCardCount(WidgetTester tester) {
  return tester
      .widgetList<Widget>(
        find.byWidgetPredicate((Widget widget) {
          final Key? key = widget.key;
          return key is ValueKey<String> &&
              key.value.startsWith('library-cloud-history-');
        }),
      )
      .length;
}

/// A bridge whose `dead-*` ids answer with an empty detail, like the engine
/// does for an upstream `series_id` used as a `book_id`.
class _EmptyDeadIdBridge extends FakeBridge {
  _EmptyDeadIdBridge({super.episodes});

  @override
  Future<SeriesDetailDto> seriesDetail({required String seriesId}) {
    if (seriesId.startsWith('dead-')) {
      return Future<SeriesDetailDto>.value(
        SeriesDetailDto(
          id: seriesId,
          title: 'Series $seriesId',
          coverUrl: '',
          description: '',
          tags: const <String>[],
          statusLabel: '',
          totalEpisodes: 0,
          upcoming: false,
          episodes: const <EpisodeRefDto>[],
        ),
      );
    }
    return super.seriesDetail(seriesId: seriesId);
  }
}

FakeBridge _threeEpisodeBridge() => _EmptyDeadIdBridge(
  episodes: <String, List<EpisodeRefDto>>{
    ...FakeBridge.defaultEpisodes(),
    's1': const <EpisodeRefDto>[
      EpisodeRefDto(
        id: 's1-e1',
        number: 1,
        title: 'Episode 1',
        durationMs: 60000,
      ),
      EpisodeRefDto(
        id: 's1-e2',
        number: 2,
        title: 'Episode 2',
        durationMs: 60000,
      ),
      EpisodeRefDto(
        id: 's1-e3',
        number: 3,
        title: 'Episode 3',
        durationMs: 60000,
      ),
    ],
  },
);

/// Runs the phone-remote path ([openSeriesOnTv]) inside the pumped app, so the
/// real router captures whatever the resume resolution decided.
class _PhonePickButton extends ConsumerWidget {
  const _PhonePickButton(this.pick);

  final PhoneInputPickDto pick;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton(
    onPressed: () =>
        openSeriesOnTv(ref: ref, router: GoRouter.of(context), pick: pick),
    child: const Text('phone-pick'),
  );
}

void main() {
  test('library_controller_defaults_to_account_when_signing_in', () async {
    final FakeBridge bridge = FakeBridge();
    final AppDatabase database = AppDatabase.memory();
    final LibraryController controller = LibraryController(bridge, database);
    addTearDown(controller.dispose);
    addTearDown(database.close);

    expect(controller.scope, LibraryScope.local);
    expect(controller.signedIn, isFalse);

    // Restoring or completing a sign-in is a null -> credentials transition:
    // the Library opens on Account and starts loading the cloud shelf.
    controller.setCredentials('{"token":"x"}');
    expect(controller.scope, LibraryScope.account);
    expect(controller.signedIn, isTrue);
    await pumpEventQueue();
    expect(bridge.callCount('cloud_favorites'), greaterThanOrEqualTo(1));

    // The user can still move back to Local, and a refreshed credential blob
    // must not yank the shelf back to Account.
    await controller.selectScope(LibraryScope.local);
    expect(controller.scope, LibraryScope.local);
    controller.setCredentials('{"token":"y"}');
    expect(controller.scope, LibraryScope.local);
    expect(controller.signedIn, isTrue);

    // Re-selecting Account loads cloud rows again.
    await controller.selectScope(LibraryScope.account);
    expect(controller.scope, LibraryScope.account);
    expect(bridge.callCount('cloud_favorites'), greaterThanOrEqualTo(2));

    // Signing out returns to Local and drops every cloud row.
    controller.setCredentials(null);
    expect(controller.scope, LibraryScope.local);
    expect(controller.signedIn, isFalse);
    expect(controller.cloudFavorites, isEmpty);
    expect(controller.cloudHistory, isEmpty);
    expect(controller.cloudReservations, isEmpty);
  });

  test(
    'history_row_with_a_dead_id_heals_to_the_canonical_id',
    () async {
      final FakeBridge bridge = _threeEpisodeBridge();
      final AppDatabase database = AppDatabase.memory();
      addTearDown(database.close);
      await database.saveHistory(
        seriesId: 'dead-1',
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
        episodeId: 's1-e2',
        episodeIndex: 1,
        positionMs: 5000,
        durationMs: 60000,
        totalEpisodes: 3,
      );

      final PlaybackTarget target = await resolvePlaybackTarget(
        bridge: bridge,
        database: database,
        credentialsJson: null,
        seriesId: 'dead-1',
        title: 'Fake Drama One',
        episodeId: 's1-e2',
      );

      expect(target.seriesId, 's1');
      expect(target.episodeId, 's1-e2');
      expect(target.startMs, 5000);

      // The repair sticks: the dead row is gone and the canonical row kept the
      // resumed position. The stored index was 1, so only adopting the healed
      // episode's own number can make it 2.
      final LocalHistoryData row = (await database.history()).single;
      expect(row.seriesId, 's1');
      expect(row.episodeId, 's1-e2');
      expect(row.episodeIndex, 2);
      expect(row.positionMs, 5000);
      expect(
        row.durationMs,
        60000,
        reason: 'rewriting the series id must preserve the duration',
      );
    },
  );

  test(
    'healing_never_stores_the_vendors_missing_episode_number',
    () async {
      // A vendor episode row with neither `vid_index` nor `number` arrives as
      // 0 (`catalog/detail.rs` defaults it). §2.3 reserves 0 for legacy rows,
      // so repairing a dead series id must keep the number the row had.
      final FakeBridge bridge = _EmptyDeadIdBridge(
        episodes: <String, List<EpisodeRefDto>>{
          ...FakeBridge.defaultEpisodes(),
          's1': const <EpisodeRefDto>[
            EpisodeRefDto(
              id: 's1-e1',
              number: 1,
              title: 'Episode 1',
              durationMs: 60000,
            ),
            EpisodeRefDto(
              id: 's1-e2',
              number: 0,
              title: 'Episode 2',
              durationMs: 60000,
            ),
          ],
        },
      );
      final AppDatabase database = AppDatabase.memory();
      addTearDown(database.close);
      await database.saveHistory(
        seriesId: 'dead-1',
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
        episodeId: 's1-e2',
        episodeIndex: 2,
        positionMs: 5000,
        durationMs: 60000,
        totalEpisodes: 2,
      );

      await resolvePlaybackTarget(
        bridge: bridge,
        database: database,
        credentialsJson: null,
        seriesId: 'dead-1',
        title: 'Fake Drama One',
        episodeId: 's1-e2',
      );

      final LocalHistoryData row = (await database.history()).single;
      expect(row.seriesId, 's1');
      expect(row.episodeId, 's1-e2');
      expect(row.episodeIndex, 2);
    },
  );

  test(
    'healing_a_series_id_never_relabels_another_episode',
    () async {
      // The single local row is found, belongs to episode 3, and its series id
      // is dead. Resolving episode 2 must repair the series id without moving
      // this resume point onto the episode being tapped.
      final FakeBridge bridge = _threeEpisodeBridge();
      final AppDatabase database = AppDatabase.memory();
      addTearDown(database.close);
      await database.saveHistory(
        seriesId: 'dead-1',
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
        episodeId: 's1-e3',
        episodeIndex: 3,
        positionMs: 9000,
        durationMs: 60000,
        totalEpisodes: 3,
      );

      final PlaybackTarget target = await resolvePlaybackTarget(
        bridge: bridge,
        database: database,
        credentialsJson: null,
        seriesId: 'dead-1',
        title: 'Fake Drama One',
        episodeId: 's1-e2',
      );

      expect(target.seriesId, 's1');
      expect(target.episodeId, 's1-e2');
      // The local row belongs to episode 3, so its position says nothing about
      // episode 2: open it at the start instead of episode 3's timestamp.
      expect(target.startMs, 0);

      // The row was healed but still describes episode 3 at 9 s.
      final LocalHistoryData row = (await database.history()).single;
      expect(row.seriesId, 's1');
      expect(row.episodeId, 's1-e3');
      expect(row.episodeIndex, 3);
      expect(row.positionMs, 9000);
    },
  );

  test('history_row_with_an_unknown_title_falls_through', () async {
    final FakeBridge bridge = _threeEpisodeBridge();
    final AppDatabase database = AppDatabase.memory();
    addTearDown(database.close);
    await database.saveHistory(
      seriesId: 'dead-1',
      title: 'Unknown Drama',
      coverUrl: 'https://cdn.test/dead.jpg',
      episodeId: 'gone-e9',
      episodeIndex: 3,
      positionMs: 7000,
      durationMs: 60000,
      totalEpisodes: 3,
    );

    final PlaybackTarget target = await resolvePlaybackTarget(
      bridge: bridge,
      database: database,
      credentialsJson: null,
      seriesId: 'dead-1',
      title: 'Unknown Drama',
      episodeId: 'gone-e9',
    );

    expect(target.seriesId, 'dead-1');
    expect(target.episodeId, 'gone-e9');
    expect(target.startMs, 7000);
    expect((await database.history()).single.seriesId, 'dead-1');
  });

  test('history_row_without_a_known_episode_starts_episode_one', () async {
    final FakeBridge bridge = _threeEpisodeBridge();
    final AppDatabase database = AppDatabase.memory();
    addTearDown(database.close);
    await database.saveHistory(
      seriesId: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      episodeId: 's1-e9',
      episodeIndex: 0,
      positionMs: 42000,
      durationMs: 60000,
      totalEpisodes: 3,
    );

    final PlaybackTarget target = await resolvePlaybackTarget(
      bridge: bridge,
      database: database,
      credentialsJson: null,
      seriesId: 's1',
      title: 'Fake Drama One',
      episodeId: 's1-e9',
    );

    expect(target.seriesId, 's1');
    expect(target.episodeId, 's1-e1');
    expect(target.startMs, 0);
  });

  test('history_row_prefers_the_newer_of_local_and_cloud', () async {
    final FakeBridge bridge = _threeEpisodeBridge();
    final AppDatabase database = AppDatabase.memory();
    addTearDown(database.close);
    await database.saveHistory(
      seriesId: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      episodeId: 's1-e1',
      episodeIndex: 1,
      positionMs: 10000,
      durationMs: 60000,
      totalEpisodes: 3,
      updatedAtMs: 1000,
    );
    bridge.history.add(
      const CloudProgressDto(
        seriesId: 's1',
        episodeId: 's1-e1',
        vidIndex: 0,
        currentPlayMs: 42000,
        totalMs: 60000,
        progressRate: 0.7,
        readTimestampMs: 2000,
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
      ),
    );

    final PlaybackTarget target = await resolvePlaybackTarget(
      bridge: bridge,
      database: database,
      credentialsJson: '{"cookie":"sessionid=test"}',
      seriesId: 's1',
      title: 'Fake Drama One',
      episodeId: 's1-e1',
    );

    expect(target.seriesId, 's1');
    expect(target.episodeId, 's1-e1');
    expect(
      target.startMs,
      42000,
      reason: 'the cloud row is newer than the local row',
    );
  });

  test('cloud_history_duplicates_resolve_to_the_newest_row', () async {
    // Cloud history keeps one row per vendor id, so the same drama can appear
    // twice. The stale duplicate must never decide the resume point: here it is
    // older than the local row (which would then look newer) while the newest
    // duplicate is newer than it.
    final FakeBridge bridge = _threeEpisodeBridge();
    final AppDatabase database = AppDatabase.memory();
    addTearDown(database.close);
    await database.saveHistory(
      seriesId: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      episodeId: 's1-e1',
      episodeIndex: 1,
      positionMs: 10000,
      durationMs: 60000,
      totalEpisodes: 3,
      updatedAtMs: 5000,
    );
    bridge.history.addAll(const <CloudProgressDto>[
      CloudProgressDto(
        seriesId: 's1',
        episodeId: 's1-e3',
        vidIndex: 2,
        currentPlayMs: 9000,
        totalMs: 60000,
        progressRate: 0.15,
        readTimestampMs: 1000,
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
      ),
      CloudProgressDto(
        seriesId: 's1',
        episodeId: 's1-e2',
        vidIndex: 1,
        currentPlayMs: 42000,
        totalMs: 60000,
        progressRate: 0.7,
        readTimestampMs: 9000,
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
      ),
    ]);

    // The episode being resolved is the one the newest duplicate describes, so
    // its position is used and the stale first row did not win.
    final PlaybackTarget target = await resolvePlaybackTarget(
      bridge: bridge,
      database: database,
      credentialsJson: '{"cookie":"sessionid=test"}',
      seriesId: 's1',
      title: 'Fake Drama One',
      episodeId: 's1-e2',
    );

    expect(target.seriesId, 's1');
    expect(
      target.startMs,
      42000,
      reason: 'the newest duplicate decides, not the first row in the list',
    );
  });

  test('a_newer_row_for_another_episode_starts_at_zero', () async {
    // The cloud row is newer than the local one, but it describes episode 2
    // while episode 1 is being opened: its timestamp means nothing here, so
    // playback starts at 0 instead of a sibling episode's position.
    final FakeBridge bridge = _threeEpisodeBridge();
    final AppDatabase database = AppDatabase.memory();
    addTearDown(database.close);
    await database.saveHistory(
      seriesId: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      episodeId: 's1-e1',
      episodeIndex: 1,
      positionMs: 10000,
      durationMs: 60000,
      totalEpisodes: 3,
      updatedAtMs: 5000,
    );
    bridge.history.add(
      const CloudProgressDto(
        seriesId: 's1',
        episodeId: 's1-e2',
        vidIndex: 1,
        currentPlayMs: 42000,
        totalMs: 60000,
        progressRate: 0.7,
        readTimestampMs: 9000,
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
      ),
    );

    final PlaybackTarget target = await resolvePlaybackTarget(
      bridge: bridge,
      database: database,
      credentialsJson: '{"cookie":"sessionid=test"}',
      seriesId: 's1',
      title: 'Fake Drama One',
      episodeId: 's1-e1',
    );

    expect(target.episodeId, 's1-e1');
    expect(target.startMs, 0);
  });

  testWidgets(
    'cloud_history_duplicates_resume_the_newest_episode',
    (WidgetTester tester) async {
      // Same duplicates, resolved through the phone-remote path, so the episode
      // choice (not just the position) is pinned: the stale first row points at
      // episode 3, the newest at episode 2.
      final FakeBridge bridge = _threeEpisodeBridge();
      final h = TestHarness(
        bridge: bridge,
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      await h.database.saveHistory(
        seriesId: 's1',
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
        episodeId: 's1-e1',
        episodeIndex: 1,
        positionMs: 10000,
        durationMs: 60000,
        totalEpisodes: 3,
        updatedAtMs: 5000,
      );
      bridge.history.addAll(const <CloudProgressDto>[
        CloudProgressDto(
          seriesId: 's1',
          episodeId: 's1-e3',
          vidIndex: 2,
          currentPlayMs: 9000,
          totalMs: 60000,
          progressRate: 0.15,
          readTimestampMs: 1000,
          title: 'Fake Drama One',
          coverUrl: 'https://cdn.test/s1.jpg',
        ),
        CloudProgressDto(
          seriesId: 's1',
          episodeId: 's1-e2',
          vidIndex: 1,
          currentPlayMs: 42000,
          totalMs: 60000,
          progressRate: 0.7,
          readTimestampMs: 9000,
          title: 'Fake Drama One',
          coverUrl: 'https://cdn.test/s1.jpg',
        ),
      ]);

      await h.pump(
        tester,
        const _PhonePickButton(
          PhoneInputPickDto(
            seriesId: 's1',
            title: 'Fake Drama One',
            firstEpisodeId: 's1-e1',
          ),
        ),
      );
      await tester.tap(find.text('phone-pick'));
      await tester.pumpAndSettle();

      expect(h.lastPath, '/player/s1/s1-e2');
      expect(h.lastQuery['startMs'], '42000');
    },
  );

  testWidgets(
    'library_opens_on_account_when_signed_in_and_keeps_the_tabs_separate',
    (WidgetTester tester) async {
      final h = TestHarness(
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      await h.database.addFavorite(
        seriesId: 'local-1',
        title: 'Local Fave One',
        coverUrl: 'https://cdn.test/local1.jpg',
        episodeCount: 3,
      );
      await h.database.saveHistory(
        seriesId: 'local-2',
        title: 'Local History Two',
        coverUrl: 'https://cdn.test/local2.jpg',
        episodeId: 'local-2-e1',
        episodeIndex: 0,
        positionMs: 42000,
        durationMs: 600000,
        totalEpisodes: 12,
      );
      h.bridge.favorites.add('s1');
      h.bridge.reservations.addAll(<String>['s1', 's3']);

      await h.pump(tester, const LibraryScreen());

      // Restoring credentials opens the Account shelf and loads cloud rows
      // without the user having to pick the Account tab first.
      expect(find.text('Fake Drama One'), findsOneWidget);
      expect(find.text('Local Fave One'), findsNothing);
      expect(h.bridge.callCount('cloud_favorites'), greaterThanOrEqualTo(1));

      // Reservations default to the online filter.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-reservations')),
      );
      await tester.pumpAndSettle();
      expect(
        h.bridge.callsTo('cloud_reservations').last.args['online'],
        isTrue,
      );
      expect(find.text('Fake Variety Three'), findsOneWidget);

      // Upcoming swaps the filter on the same call.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-filter-upcoming')),
      );
      await tester.pumpAndSettle();
      expect(
        h.bridge.callsTo('cloud_reservations').last.args['online'],
        isFalse,
      );

      // Back to the online pill, then back to Local.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-filter-online')),
      );
      await tester.pumpAndSettle();
      expect(
        h.bridge.callsTo('cloud_reservations').last.args['online'],
        isTrue,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('library-tab-local')),
      );
      await tester.pumpAndSettle();
      // Local keeps its own rows and never shows the cloud shelf.
      expect(find.text('Local Fave One'), findsOneWidget);
      expect(find.text('Fake Drama One'), findsNothing);

      // Local / Watch History uses the same grid as Favorites, with a resume
      // badge and clear action on each poster.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-history')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('Local History Two'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('library-history-local-2')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('library-history-clear-local-2')),
        findsOneWidget,
      );
      expect(find.text('Resume · 00:42'), findsOneWidget);
      expect(find.text('Fake Drama One'), findsNothing);

      // A local favourite card opens its detail route.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-favorites')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('library-favorite-local-1')),
      );
      await tester.pumpAndSettle();
      expect(h.lastPath, '/detail/local-1');

      // The resume route is built with the stored position as startMs.
      expect(
        playerRouteFor(
          seriesId: 'local-2',
          episodeId: 'local-2-e1',
          startMs: 42000,
        ),
        '/player/local-2/local-2-e1?startMs=42000',
      );
    },
  );

  testWidgets(
    'library_history_poster_tap_resumes_the_player_at_startMs',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.database.saveHistory(
        seriesId: 'local-2',
        title: 'Local History Two',
        coverUrl: 'https://cdn.test/local2.jpg',
        episodeId: 'local-2-e1',
        episodeIndex: 1,
        positionMs: 42000,
        durationMs: 600000,
        totalEpisodes: 12,
      );
      await h.pump(tester, const LibraryScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-history')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ep 1 · 00:42'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('library-history-local-2')),
      );
      await tester.pumpAndSettle();
      expect(h.lastPath, '/player/local-2/local-2-e1');
      expect(h.lastQuery['startMs'], '42000');
    },
  );

  testWidgets(
    'library_history_clear_button_removes_the_local_resume_point',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.database.saveHistory(
        seriesId: 'local-2',
        title: 'Local History Two',
        coverUrl: 'https://cdn.test/local2.jpg',
        episodeId: 'local-2-e1',
        episodeIndex: 0,
        positionMs: 42000,
        durationMs: 600000,
        totalEpisodes: 12,
      );
      await h.pump(tester, const LibraryScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-history')),
      );
      await tester.pumpAndSettle();
      expect(await h.database.history(), hasLength(1));

      await tester.tap(
        find.byKey(const ValueKey<String>('library-history-clear-local-2')),
      );
      await tester.pumpAndSettle();
      expect(await h.database.history(), isEmpty);
      expect(
        find.byKey(const ValueKey<String>('library-history-local-2')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('library-empty')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'library_cloud_history_shows_real_titles_and_covers',
    (WidgetTester tester) async {
      final h = TestHarness(
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      h.bridge.responses['cloud_history'] = <CloudProgressDto>[
        CloudProgressDto(
          seriesId: '900',
          episodeId: 'e1',
          vidIndex: 3,
          currentPlayMs: 1000,
          totalMs: 4000,
          progressRate: 0.25,
          readTimestampMs: 1700000000000,
          title: 'Cloud Drama',
          coverUrl: 'https://cdn.test/900.jpg',
        ),
        // A row upstream left blank falls back to the series id as its label.
        CloudProgressDto(
          seriesId: '901',
          episodeId: 'e2',
          vidIndex: 0,
          currentPlayMs: 10,
          totalMs: 20,
          progressRate: 0.5,
          readTimestampMs: 1700000000000,
          title: '',
          coverUrl: '',
        ),
      ];

      await h.pump(tester, const LibraryScreen());

      // Cloud history is only reachable after the user selects Account.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-tab-account')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-cloud-history')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('Cloud Drama'), findsOneWidget);
      expect(find.text('901'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('library-cloud-history-900')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('library-cloud-history-901')),
        findsOneWidget,
      );
      expect(find.text('Ep 4 · 00:01'), findsOneWidget);
      expect(find.text('Ep 1 · 00:00'), findsOneWidget);
    },
  );

  testWidgets(
    'cloud_history_collapses_duplicate_rows',
    (WidgetTester tester) async {
      final h = TestHarness(
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      // One drama exposed under two vendor ids, plus a genuinely distinct row.
      h.bridge.history.addAll(<CloudProgressDto>[
        CloudProgressDto(
          seriesId: 'dup-old',
          episodeId: 'dup-old-e1',
          vidIndex: 0,
          currentPlayMs: 1000,
          totalMs: 4000,
          progressRate: 0.25,
          readTimestampMs: 1700000000000,
          title: 'Dup Drama',
          coverUrl: 'https://cdn.test/dup.jpg',
        ),
        CloudProgressDto(
          seriesId: 'dup-new',
          episodeId: 'dup-new-e2',
          vidIndex: 1,
          currentPlayMs: 2000,
          totalMs: 4000,
          progressRate: 0.5,
          readTimestampMs: 1700000009000,
          title: 'Dup Drama',
          coverUrl: 'https://cdn.test/dup.jpg',
        ),
        CloudProgressDto(
          seriesId: 'other',
          episodeId: 'other-e1',
          vidIndex: 0,
          currentPlayMs: 500,
          totalMs: 4000,
          progressRate: 0.1,
          readTimestampMs: 1700000005000,
          title: 'Other Drama',
          coverUrl: 'https://cdn.test/other.jpg',
        ),
      ]);

      await h.pump(tester, const LibraryScreen());
      await tester.tap(
        find.byKey(const ValueKey<String>('library-tab-account')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-cloud-history')),
      );
      await tester.pumpAndSettle();

      expect(_cloudHistoryCardCount(tester), 2);
      // The newer read timestamp wins the collapsed drama.
      expect(
        find.byKey(const ValueKey<String>('library-cloud-history-dup-new')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('library-cloud-history-dup-old')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('library-cloud-history-other')),
        findsOneWidget,
      );
      expect(find.text('Dup Drama'), findsOneWidget);
    },
  );

  testWidgets(
    'library_cloud_failure_surfaces_the_error_card',
    (WidgetTester tester) async {
      final h = TestHarness(
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      h.bridge.failWith('cloud_favorites');

      await h.pump(tester, const LibraryScreen());

      // Signing in opens Account immediately, so the failing cloud read shows
      // its error card without an extra tab switch.
      expect(find.text('Something went wrong'), findsOneWidget);
      expect(find.text('Fake Drama One'), findsNothing);

      // Local stays usable; the failure belongs to the cloud shelf.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-tab-local')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('library-empty')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'library_signed_in_puts_the_remote_on_the_first_favourite',
    (WidgetTester tester) async {
      // A signed-in Library opens on Account→Favourites, so the D-pad should
      // already sit on the first poster instead of the Local/Account toggle:
      // that is what the user reaches for right away.
      final h = TestHarness(
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      h.bridge.favorites.addAll(<String>['s1', 's3']);

      await h.pump(tester, const LibraryScreen());
      await tester.pumpAndSettle();

      final Finder firstCard = find.byKey(
        const ValueKey<String>('library-cloud-favorite-s1'),
      );
      expect(firstCard, findsOneWidget);
      expect(_hasPrimaryFocus(tester, firstCard), isTrue);

      // The request is one-shot: leaving Account and coming back must not yank
      // the remote back onto the shelf while the user is on the toggles.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-tab-local')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('library-tab-account')),
      );
      await tester.pumpAndSettle();
      expect(firstCard, findsOneWidget);
      expect(
        _hasPrimaryFocus(tester, firstCard),
        isFalse,
        reason: 'the shelf only grabs focus on the first load',
      );
    },
  );
}

/// True when the primary focus is [finder]'s element or sits inside it, i.e.
/// the D-pad currently rests on the widget that finder points at.
bool _hasPrimaryFocus(WidgetTester tester, Finder finder) {
  final BuildContext target = tester.element(finder);
  final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return false;
  bool found = identical(focused, target);
  focused.visitAncestorElements((Element element) {
    if (element == target) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}
