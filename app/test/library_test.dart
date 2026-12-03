// SPDX-License-Identifier: GPL-3.0-only
// Library tabs: local Drift rows never mix with cloud rows. Signing in opens
// on the Account shelf; cloud history rows carry real titles and covers.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/features/library/library_screen.dart';

import 'support/harness.dart';

void main() {
  testWidgets(
    'library_separates_local_and_account_tabs_and_online_upcoming_reservations',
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

      // Signed-in default: the Library opens on the Account shelf, so cloud
      // favourites load without a manual tab switch.
      expect(find.text('Fake Drama One'), findsOneWidget);
      expect(find.text('Local Fave One'), findsNothing);
      expect(h.bridge.callCount('cloud_favorites'), greaterThanOrEqualTo(1));

      // The Local tab keeps Drift rows only.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-tab-local')),
      );
      await tester.pumpAndSettle();
      // Local / Favorites shows Drift rows only.
      expect(find.text('Local Fave One'), findsOneWidget);
      expect(find.text('Fake Drama One'), findsNothing);

      // Local / Watch History shows the resume badge and MM:SS position.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-history')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Local History Two'), findsOneWidget);
      expect(find.text('Resume'), findsOneWidget);
      expect(find.text('00:42'), findsOneWidget);
      expect(find.text('Fake Drama One'), findsNothing);

      // Account tab: cloud favourites replace, never merge with, local rows.
      await tester.tap(
        find.byKey(const ValueKey<String>('library-tab-account')),
      );
      await tester.pumpAndSettle();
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
      // The Local tab keeps its own sub-section, and its rows are back.
      expect(find.text('Local History Two'), findsOneWidget);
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

      // Resume rows target the player at the stored position. The harness only
      // captures one- and two-segment routes, so the URL is checked directly.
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

      await tester.tap(
        find.byKey(const ValueKey<String>('library-sub-cloud-history')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Cloud Drama'), findsOneWidget);
      expect(find.text('901'), findsOneWidget);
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

      // The signed-in default (Account) is where the failure is visible.
      expect(find.text('Something went wrong'), findsOneWidget);
      expect(find.text('Fake Drama One'), findsNothing);
    },
  );
}
