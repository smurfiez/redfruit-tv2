// SPDX-License-Identifier: GPL-3.0-only
// QR sign-in, QR expiry and sign-out keep the keystore and local rows honest.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/session.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/features/account/account_controller.dart';
import 'package:redfruit_tv/features/account/account_screen.dart';

import 'support/harness.dart';

void main() {
  test(
    'restore_signs_out_only_on_the_definite_session_expired_marker',
    () async {
      final store = InMemorySecureStore('cookie=fake-session');
      final session = SessionController(store);
      final bridge = FakeBridge()
        ..failWith(
          'account_profile',
          StateError('AnyhowException(AccountSessionExpired)'),
        );
      final controller = AccountController(bridge, session);
      addTearDown(controller.dispose);
      addTearDown(session.dispose);

      await session.restore();
      await controller.validateRestoredSession(session.state.credentialsJson);

      expect(session.state.signedIn, isFalse);
      expect(await store.readCredentials(), isNull);
    },
  );

  test('restore_keeps_credentials_on_transient_profile_failures', () async {
    final store = InMemorySecureStore('cookie=fake-session');
    final session = SessionController(store);
    final bridge = FakeBridge()
      ..failWith(
        'account_profile',
        StateError('transient network error: connection reset'),
      );
    final controller = AccountController(bridge, session);
    addTearDown(controller.dispose);
    addTearDown(session.dispose);

    await session.restore();
    await controller.validateRestoredSession(session.state.credentialsJson);

    expect(session.state.signedIn, isTrue);
    expect(await store.readCredentials(), 'cookie=fake-session');
    expect(controller.cloudAccountNotProvisioned, isFalse);
  });

  testWidgets(
    'qr_login_polls_pending_scanned_authorized_and_saves_to_secure_store',
    (WidgetTester tester) async {
      final h = TestHarness(
        bridge: FakeBridge(
          qrStates: <String>['pending', 'scanned', 'authorized'],
        ),
      );
      await h.pump(tester, const AccountScreen());

      // Signed out: the QR is on screen and the flow waits for a scan.
      expect(find.byKey(const ValueKey<String>('account-qr')), findsOneWidget);
      expect(find.text('Waiting for scan…'), findsOneWidget);
      expect(h.container.read(sessionProvider).signedIn, isFalse);

      for (var i = 0; i < 3; i++) {
        await h.advance(tester, const Duration(seconds: 3));
        if (h.container.read(sessionProvider).signedIn) break;
      }

      expect(h.bridge.callCount('qr_poll'), greaterThanOrEqualTo(3));
      expect(await h.secureStore.readCredentials(), 'cookie=fake-session');
      expect(h.container.read(sessionProvider).signedIn, isTrue);
      expect(h.bridge.callCount('account_profile'), greaterThanOrEqualTo(1));

      // Signed in: profile and sign-out are visible, the QR is gone.
      expect(find.text('Fake Viewer'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('account-sign-out')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey<String>('account-qr')), findsNothing);

      await h.show(tester, const SizedBox.shrink());
    },
  );

  testWidgets(
    'cloud_not_provisioned_marker_shows_official_app_login_guidance',
    (WidgetTester tester) async {
      final h = TestHarness(
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      h.bridge.failWith(
        'account_profile',
        StateError('AnyhowException(AccountNotProvisioned: empty biz_user_id)'),
      );

      await h.pump(tester, const AccountScreen());

      expect(
        find.text(
          'Cloud sync is not set up for this account yet. Log in once in the '
          'official Hongguo app first, then try again.',
        ),
        findsOneWidget,
      );
      expect(h.container.read(sessionProvider).signedIn, isTrue);
      expect(await h.secureStore.readCredentials(), 'cookie=fake-session');
      expect(find.byKey(const ValueKey<String>('account-qr')), findsNothing);

      await h.show(tester, const SizedBox.shrink());
    },
  );

  testWidgets('qr_expiry_does_not_persist_credentials_and_shows_refresh', (
    WidgetTester tester,
  ) async {
    final h = TestHarness(bridge: FakeBridge(qrStates: <String>['expired']));
    await h.pump(tester, const AccountScreen());
    expect(h.bridge.callCount('qr_begin'), 1);

    await h.advance(tester, const Duration(seconds: 3));

    expect(find.text('QR Expired'), findsOneWidget);
    expect(await h.secureStore.readCredentials(), isNull);
    expect(h.container.read(sessionProvider).signedIn, isFalse);

    final Finder refresh = find.byKey(
      const ValueKey<String>('account-refresh-qr'),
    );
    expect(refresh, findsOneWidget);

    await tester.tap(refresh);
    await tester.pumpAndSettle();

    expect(h.bridge.callCount('qr_begin'), 2);
    expect(find.text('QR Expired'), findsNothing);

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('qr_rejection_stops_polling_and_shows_retry', (
    WidgetTester tester,
  ) async {
    final h = TestHarness(bridge: FakeBridge(qrStates: <String>['rejected']));
    await h.pump(tester, const AccountScreen());
    expect(h.bridge.callCount('qr_begin'), 1);

    await h.advance(tester, const Duration(seconds: 3));

    expect(h.bridge.callCount('qr_poll'), 1);
    expect(await h.secureStore.readCredentials(), isNull);
    expect(h.container.read(sessionProvider).signedIn, isFalse);

    final Finder retry = find.byKey(const ValueKey<String>('account-retry-qr'));
    expect(retry, findsOneWidget);

    // Polling has stopped: advancing further triggers no more polls.
    await h.advance(tester, const Duration(seconds: 6));
    expect(h.bridge.callCount('qr_poll'), 1);

    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(h.bridge.callCount('qr_begin'), 2);

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('logout_clears_secure_store_and_preserves_local_drift_records', (
    WidgetTester tester,
  ) async {
    final h = TestHarness(
      secureStore: InMemorySecureStore('cookie=fake-session'),
    );
    await h.database.addFavorite(
      seriesId: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      badge: 'Hot',
      episodeCount: 2,
    );
    await h.database.saveHistory(
      seriesId: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      episodeId: 's1-e1',
      episodeIndex: 0,
      positionMs: 42000,
      durationMs: 60000,
      totalEpisodes: 2,
    );

    await h.pump(tester, const AccountScreen());

    await tester.tap(find.byKey(const ValueKey<String>('account-sign-out')));
    await tester.pumpAndSettle();

    // The confirmation states, verbatim, that local records survive.
    expect(
      find.text(
        'Your local favorites and watch history on this TV will not be deleted.',
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('account-sign-out-confirm')),
    );
    await tester.pumpAndSettle();

    expect(await h.secureStore.readCredentials(), isNull);
    expect(h.container.read(sessionProvider).signedIn, isFalse);

    final favorites = await h.database.favorites();
    final history = await h.database.history();
    expect(favorites.single.seriesId, 's1');
    expect(history.single.seriesId, 's1');
    expect(history.single.positionMs, 42000);

    await h.show(tester, const SizedBox.shrink());
  });
}
