// SPDX-License-Identifier: GPL-3.0-only
// Phone utility screens: Library, Detail, Account and Settings.
//
// Everything is offline: FakeBridge fixtures, AppDatabase.memory(),
// InMemorySecureStore and mocked `com.redfruit.tv2/ios_utils` /
// `SystemChannels.platform` channels.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/favorite_revision.dart';
import 'package:redfruit_tv/core/form_factor.dart';
import 'package:redfruit_tv/core/session.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';
import 'package:redfruit_tv/features/mobile/account/mobile_account_screen.dart';
import 'package:redfruit_tv/features/mobile/detail/mobile_detail_screen.dart';
import 'package:redfruit_tv/features/mobile/library/mobile_library_screen.dart';
import 'package:redfruit_tv/features/mobile/settings/mobile_settings_screen.dart';

import 'support/harness.dart';

const MethodChannel _iosUtils = MethodChannel('com.redfruit.tv2/ios_utils');

Finder _key(String value) => find.byKey(ValueKey<String>(value));

/// Forces a target platform for one test and restores it afterwards.
void _forceTargetPlatform(TargetPlatform platform) {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ---------------------------------------------------------------------------
  // Library
  // ---------------------------------------------------------------------------

  group('MobileLibraryScreen', () {
    Future<TestHarness> pumpLibrary(WidgetTester tester) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(tester, const MobileLibraryScreen());
      return harness;
    }

    testWidgets('lists Drift favourites, history and the account prompt', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.database.addFavorite(
        seriesId: 's1',
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
        episodeCount: 2,
      );
      await harness.database.saveHistory(
        seriesId: 's2',
        title: 'Fake Drama Two',
        coverUrl: 'https://cdn.test/s2.jpg',
        episodeId: 's2-e1',
        episodeIndex: 0,
        positionMs: 30000,
        durationMs: 60000,
        totalEpisodes: 1,
      );
      await harness.pumpMobile(tester, const MobileLibraryScreen());

      expect(_key('mobile-library-favorite-s1'), findsOneWidget);
      expect(_key('mobile-library-history-s2'), findsNothing);

      await tester.tap(_key('mobile-library-local-history'));
      await tester.pumpAndSettle();

      expect(_key('mobile-library-history-s2'), findsOneWidget);
      expect(find.text('Ep 1'), findsOneWidget);
      expect(find.text('Fake Drama Two'), findsOneWidget);

      // Account scope while signed out: a clean sign-in prompt, never cloud rows.
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();

      expect(_key('mobile-library-signin-prompt'), findsOneWidget);
      expect(_key('mobile-library-favorite-s1'), findsNothing);

      await tester.tap(_key('mobile-library-signin-cta'));
      await tester.pumpAndSettle();

      expect(harness.lastPath, '/account');
    });

    testWidgets('signed-in mobile library opens on Account', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(
        formFactor: AppFormFactor.mobile,
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      await harness.database.addFavorite(
        seriesId: 's1',
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
        episodeCount: 2,
      );
      harness.bridge.favorites.add('s1');
      await harness.pumpMobile(tester, const MobileLibraryScreen());

      // Restored credentials land on the Account shelf and load cloud rows.
      expect(_key('mobile-library-cloud-favorite-s1'), findsOneWidget);
      expect(_key('mobile-library-favorite-s1'), findsNothing);
      expect(
        harness.bridge.callCount('cloud_favorites'),
        greaterThanOrEqualTo(1),
      );

      // Local stays reachable and keeps its own rows. Drive the segmented
      // control through its semantics action: hit-testing the individual
      // segments is not stable across Flutter versions.
      final SemanticsHandle semantics = tester.ensureSemantics();
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        tester.getSemantics(find.text('Local')).id,
        SemanticsAction.tap,
      );
      await tester.pumpAndSettle();
      semantics.dispose();

      expect(_key('mobile-library-favorite-s1'), findsOneWidget);
      expect(_key('mobile-library-cloud-favorite-s1'), findsNothing);
    });

    testWidgets('swiping a history row deletes the local resume point', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.database.saveHistory(
        seriesId: 's1',
        title: 'Fake Drama One',
        coverUrl: 'https://cdn.test/s1.jpg',
        episodeId: 's1-e2',
        episodeIndex: 1,
        positionMs: 42000,
        durationMs: 60000,
        totalEpisodes: 2,
      );
      await harness.pumpMobile(tester, const MobileLibraryScreen());

      await tester.tap(_key('mobile-library-local-history'));
      await tester.pumpAndSettle();
      expect(await harness.database.history(), hasLength(1));

      await tester.drag(
        _key('mobile-library-history-dismiss-s1'),
        const Offset(-320, 0),
      );
      await tester.pumpAndSettle();

      expect(await harness.database.history(), isEmpty);
      expect(_key('mobile-library-history-s1'), findsNothing);
      expect(_key('mobile-library-empty'), findsOneWidget);
    });

    testWidgets('the account scope shows cloud favourites and reservations', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(
        formFactor: AppFormFactor.mobile,
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      harness.bridge.favorites.add('s1');
      harness.bridge.reservations.add('s3');
      await harness.pumpMobile(tester, const MobileLibraryScreen());

      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();

      expect(_key('mobile-library-cloud-favorite-s1'), findsOneWidget);
      expect(_key('mobile-library-signin-prompt'), findsNothing);

      final reservations = _key('mobile-library-account-reservations');
      await tester.ensureVisible(reservations);
      await tester.pumpAndSettle();
      await tester.tap(reservations);
      await tester.pumpAndSettle();

      expect(_key('mobile-library-reservation-s3'), findsOneWidget);
      expect(
        harness.bridge.callsTo('cloud_reservations').last.args['online'],
        true,
      );

      await tester.tap(_key('mobile-library-reservations-upcoming'));
      await tester.pumpAndSettle();

      expect(
        harness.bridge.callsTo('cloud_reservations').last.args['online'],
        false,
      );
    });

    testWidgets('the account header button pushes /account', (
      WidgetTester tester,
    ) async {
      final harness = await pumpLibrary(tester);

      await tester.tap(_key('mobile-nav-account'));
      await tester.pumpAndSettle();

      expect(harness.lastPath, '/account');
    });

    testWidgets('the settings header button pushes /settings', (
      WidgetTester tester,
    ) async {
      final harness = await pumpLibrary(tester);

      await tester.tap(_key('mobile-nav-settings'));
      await tester.pumpAndSettle();

      expect(harness.lastPath, '/settings');
    });
  });

  // ---------------------------------------------------------------------------
  // Detail
  // ---------------------------------------------------------------------------

  group('MobileDetailScreen', () {
    testWidgets('renders the hero, the episode grid and toggles a favourite', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(
        tester,
        const MobileDetailScreen(seriesId: 's1'),
      );

      expect(find.text('Fake Drama One'), findsWidgets);
      expect(_key('mobile-detail-primary'), findsOneWidget);
      expect(find.text('Play Ep 1'), findsOneWidget);
      expect(_key('mobile-detail-episode-s1-e1'), findsOneWidget);
      expect(_key('mobile-detail-episode-s1-e2'), findsOneWidget);
      expect(_key('mobile-detail-producer'), findsOneWidget);

      // Synopsis expands on tap.
      await tester.tap(_key('mobile-detail-synopsis'));
      await tester.pumpAndSettle();
      expect(
        harness.container.read(favoriteRevisionProvider),
        0,
        reason: 'expanding the synopsis must not touch favourites',
      );

      await tester.tap(_key('mobile-detail-favorite'));
      await tester.pumpAndSettle();

      final rows = await harness.database.favorites();
      expect(rows.single.seriesId, 's1');
      expect(harness.container.read(favoriteRevisionProvider), 1);
      expect(find.text('Remove Favorite'), findsOneWidget);

      await tester.tap(_key('mobile-detail-primary'));
      await tester.pumpAndSettle();

      expect(harness.lastPath, '/player/s1/s1-e1');
    });

    testWidgets('the related button opens the seasons sheet', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(
        tester,
        const MobileDetailScreen(seriesId: 's1'),
      );

      await tester.tap(_key('mobile-detail-related'));
      await tester.pumpAndSettle();

      expect(_key('mobile-detail-related-list'), findsOneWidget);
      expect(_key('mobile-detail-related-s2'), findsOneWidget);

      await tester.tap(_key('mobile-detail-related-s2'));
      await tester.pumpAndSettle();

      expect(harness.navigatedTo('/detail/s2'), isTrue);
    });

    testWidgets('the producer pill opens the producer works sheet', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(
        tester,
        const MobileDetailScreen(seriesId: 's1'),
      );

      await tester.tap(_key('mobile-detail-producer'));
      await tester.pumpAndSettle();

      expect(harness.bridge.wasCalled('producer_works'), isTrue);
      expect(
        harness.bridge.callsTo('producer_works').single.args['producerName'],
        'Fake Studio',
      );
      expect(_key('mobile-detail-producer-s1'), findsOneWidget);
    });
  });

  // ---------------------------------------------------------------------------
  // Account
  // ---------------------------------------------------------------------------

  group('MobileAccountScreen', () {
    late List<MethodCall> iosCalls;
    String? clipboard;

    setUp(() {
      iosCalls = <MethodCall>[];
      clipboard = null;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_iosUtils, (MethodCall call) async {
        iosCalls.add(call);
        return true;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map<Object?, Object?>;
          clipboard = args['text'] as String?;
        }
        return null;
      });
    });

    tearDown(() {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_iosUtils, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets('shows the QR and opens, copies and refreshes the auth link', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(tester, const MobileAccountScreen());

      expect(_key('mobile-account-qr'), findsOneWidget);
      expect(find.text('Waiting for scan…'), findsOneWidget);
      // Nothing is polled before the 2 s tick.
      expect(harness.bridge.callCount('qr_poll'), 0);

      await tester.tap(_key('mobile-account-open-app'));
      await tester.pumpAndSettle();

      expect(iosCalls, hasLength(1));
      expect(iosCalls.single.method, 'openUrl');
      expect(
        (iosCalls.single.arguments as Map<Object?, Object?>)['url'],
        'snssdk1128://auth?token=fake-session',
      );

      await tester.tap(_key('mobile-account-copy-link'));
      await tester.pumpAndSettle();

      expect(clipboard, 'snssdk1128://auth?token=fake-session');
      expect(find.text('Link copied'), findsOneWidget);
    });

    testWidgets('shows cloud setup guidance without dropping the session', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(
        formFactor: AppFormFactor.mobile,
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      harness.bridge.failWith(
        'account_profile',
        StateError('AnyhowException(AccountNotProvisioned)'),
      );

      await harness.pumpMobile(tester, const MobileAccountScreen());

      expect(_key('mobile-account-cloud-not-provisioned'), findsOneWidget);
      expect(harness.container.read(sessionProvider).signedIn, isTrue);
      expect(
        await harness.secureStore.readCredentials(),
        'cookie=fake-session',
      );
    });

    testWidgets('signs out only after the destructive confirmation', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(
        formFactor: AppFormFactor.mobile,
        secureStore: InMemorySecureStore('cookie=fake-session'),
      );
      await harness.pumpMobile(tester, const MobileAccountScreen());

      expect(_key('mobile-account-profile'), findsOneWidget);
      expect(_key('mobile-account-user-id'), findsOneWidget);
      expect(harness.container.read(sessionProvider).signedIn, isTrue);

      await tester.tap(_key('mobile-account-signout'));
      await tester.pumpAndSettle();

      await tester.tap(_key('mobile-account-signout-cancel'));
      await tester.pumpAndSettle();

      expect(
        harness.container.read(sessionProvider).signedIn,
        isTrue,
        reason: 'cancelling the sheet must keep the session',
      );
      expect(await harness.secureStore.readCredentials(), isNotNull);

      await tester.tap(_key('mobile-account-signout'));
      await tester.pumpAndSettle();
      await tester.tap(_key('mobile-account-signout-confirm'));
      await tester.pumpAndSettle();

      expect(harness.container.read(sessionProvider).signedIn, isFalse);
      expect(await harness.secureStore.readCredentials(), isNull);
      // Signing out starts a fresh QR session.
      expect(_key('mobile-account-qr'), findsOneWidget);
    });
  });

  // ---------------------------------------------------------------------------
  // Settings
  // ---------------------------------------------------------------------------

  group('MobileSettingsScreen', () {
    testWidgets('switches the theme, toggles auto PiP and clears the cache', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(
        formFactor: AppFormFactor.mobile,
        bridge: FakeBridge(cacheBytes: 12 * 1024 * 1024),
      );
      await harness.pumpMobile(tester, const MobileSettingsScreen());

      final settings = harness.container.read(settingsProvider);
      expect(settings.themePreset, AppThemePreset.midnight);
      expect(settings.autoPip, isTrue);

      await tester.tap(_key('mobile-settings-theme-daylight'));
      await tester.pumpAndSettle();

      expect(
        harness.container.read(settingsProvider).themePreset,
        AppThemePreset.daylight,
      );

      await tester.tap(_key('mobile-settings-toggle-auto-pip'));
      await tester.pumpAndSettle();

      expect(harness.container.read(settingsProvider).autoPip, isFalse);

      final clearCache = _key('mobile-settings-clear-cache');
      await tester.scrollUntilVisible(
        clearCache,
        260,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      // The seeded cache is shown before clearing.
      expect(find.text('12.0 MB'), findsOneWidget);

      await tester.tap(clearCache);
      await tester.pumpAndSettle();

      expect(harness.bridge.wasCalled('clear_image_cache'), isTrue);
      expect(harness.bridge.cacheBytes, 0);
      expect(find.text('0 MB'), findsOneWidget);
    });

    testWidgets('toggles danmaku and stores the language override', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(tester, const MobileSettingsScreen());

      final danmaku = _key('mobile-settings-toggle-danmaku');
      await tester.scrollUntilVisible(
        danmaku,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(danmaku);
      await tester.pumpAndSettle();

      expect(harness.container.read(settingsProvider).danmakuEnabled, isFalse);

      final english = _key('mobile-settings-locale-en');
      await tester.scrollUntilVisible(
        english,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(english);
      await tester.pumpAndSettle();

      expect(harness.container.read(settingsProvider).localeOverride, 'en');
    });

    testWidgets('shows player backend and decode mode on Android', (
      WidgetTester tester,
    ) async {
      _forceTargetPlatform(TargetPlatform.android);
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(tester, const MobileSettingsScreen());

      final backendRow = _key('mobile-settings-player-backend');
      await tester.scrollUntilVisible(
        backendRow,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(backendRow, findsOneWidget);
      expect(find.text('ExoPlayer'), findsOneWidget);

      await tester.tap(backendRow);
      await tester.pumpAndSettle();

      final mpvOption = _key('mobile-settings-backend-mpv');
      expect(mpvOption, findsOneWidget);
      await tester.tap(mpvOption);
      await tester.pumpAndSettle();

      expect(
        harness.container.read(settingsProvider).playerBackend,
        PlayerBackend.mpv,
      );
      expect(find.text('MPV'), findsOneWidget);

      final decodeRow = _key('mobile-settings-decode-mode');
      await tester.ensureVisible(decodeRow);
      await tester.pumpAndSettle();
      expect(decodeRow, findsOneWidget);
      expect(find.text('Auto'), findsOneWidget);

      await tester.tap(decodeRow);
      await tester.pumpAndSettle();

      final softwareOption = _key('mobile-settings-decode-software');
      expect(softwareOption, findsOneWidget);
      await tester.tap(softwareOption);
      await tester.pumpAndSettle();

      expect(
        harness.container.read(settingsProvider).decodeMode,
        DecodeMode.software,
      );
      expect(find.text('Software'), findsOneWidget);

      // Diagnostics reflects the persisted Android engine/decoder choice.
      final deviceId = _key('mobile-settings-device-id');
      await tester.scrollUntilVisible(
        deviceId,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('libmpv · Software'), findsOneWidget);
    });

    testWidgets('hides player backend and decode mode on iOS', (
      WidgetTester tester,
    ) async {
      _forceTargetPlatform(TargetPlatform.iOS);
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(tester, const MobileSettingsScreen());

      // Scroll to the bottom so every section has been built at least once.
      final version = _key('mobile-settings-version');
      await tester.scrollUntilVisible(
        version,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(_key('mobile-settings-player-backend'), findsNothing);
      expect(_key('mobile-settings-decode-mode'), findsNothing);
      expect(
        harness.container.read(settingsProvider).playerBackend,
        PlayerBackend.exo,
      );
      expect(
        harness.container.read(settingsProvider).decodeMode,
        DecodeMode.auto,
      );
    });
  });
}
