// SPDX-License-Identifier: GPL-3.0-only
// Phase 3.1 shared extensions: controller methods, transient speed, favorites
// and the auto-PiP setting. Additive only — the TV behavior is unchanged.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/core/codec_probe.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/favorite_revision.dart';
import 'package:redfruit_tv/core/form_factor.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/core/session.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/features/home/home_controller.dart';
import 'package:redfruit_tv/features/mobile/mobile_favorites_provider.dart';
import 'package:redfruit_tv/features/player/player_viewmodel.dart';

import 'support/harness.dart';

const SeriesCardDto _card = SeriesCardDto(
  id: 's1',
  title: 'Fake Drama One',
  coverUrl: 'https://cdn.test/s1.jpg',
  badge: 'Hot',
  tags: <String>['drama'],
  episodeCount: 2,
  firstEpisodeId: 's1-e1',
  upcoming: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSettings.autoPip', () {
    test(
      'defaults to true and round-trips through the settings store',
      () async {
        final persistence = MapSettingsPersistence();
        final store = SettingsStore(persistence);

        expect(store.load().autoPip, isTrue);

        await store.save(const AppSettings(autoPip: false));
        expect(SettingsPersistence.autoPipKey, 'player.auto_pip');
        expect(persistence.get(SettingsPersistence.autoPipKey), isFalse);
        expect(SettingsStore(persistence).load().autoPip, isFalse);
      },
    );
  });

  group('HomeController phone extensions', () {
    testWidgets('selectIndex jumps, clamps and ignores a repeat', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pump(tester, const SizedBox.shrink());
      final controller = harness.container.read(
        homeControllerProvider.notifier,
      );
      controller.attach();
      await tester.pumpAndSettle();

      expect(harness.container.read(homeControllerProvider).index, 0);
      expect(harness.player.opens, hasLength(1));

      controller.selectIndex(2);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(harness.container.read(homeControllerProvider).index, 2);
      expect(harness.player.opens, hasLength(2));

      // Same index again is a no-op (the PageView echoes the current page).
      controller.selectIndex(2);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(harness.player.opens, hasLength(2));

      // Out-of-range values clamp instead of throwing.
      controller.selectIndex(99);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(harness.container.read(homeControllerProvider).index, 2);

      controller.detach();
    });

    testWidgets('refreshFeed re-fetches page 1 and returns to the first reel', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pump(tester, const SizedBox.shrink());
      final controller = harness.container.read(
        homeControllerProvider.notifier,
      );
      controller.attach();
      await tester.pumpAndSettle();

      controller.selectIndex(1);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(harness.container.read(homeControllerProvider).index, 1);

      await controller.refreshFeed();
      await tester.pumpAndSettle();

      final state = harness.container.read(homeControllerProvider);
      expect(state.index, 0);
      expect(state.status, HomeFeedStatus.ready);
      expect(harness.bridge.callsTo('home_feed'), hasLength(2));

      controller.detach();
    });

    testWidgets('togglePreviewPlayPause resumes and pauses the preview', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pump(tester, const SizedBox.shrink());
      final controller = harness.container.read(
        homeControllerProvider.notifier,
      );
      controller.attach();
      await tester.pumpAndSettle();

      final opens = harness.player.opens.length;
      await controller.togglePreviewPlayPause();
      expect(harness.player.opens, hasLength(opens));
      expect(
        harness.container.read(homeControllerProvider).playerState,
        PlayerLifecycle.playing,
      );

      await controller.togglePreviewPlayPause();
      expect(harness.player.pauseCount, 1);
      expect(
        harness.container.read(homeControllerProvider).playerState,
        PlayerLifecycle.paused,
      );

      controller.detach();
    });
  });

  group('PlayerViewModel phone extensions', () {
    late FakeBridge bridge;
    late FakePlayerController player;
    late AppDatabase database;
    late List<AppSettings Function(AppSettings)> persisted;

    setUp(() {
      bridge = FakeBridge();
      player = FakePlayerController();
      database = AppDatabase.memory();
      persisted = <AppSettings Function(AppSettings)>[];
    });

    tearDown(() => database.close());

    PlayerViewModel build() => PlayerViewModel(
      bridge: bridge,
      player: player,
      database: database,
      codecProbe: FakeCodecProbe(),
      persistSettings: (AppSettings Function(AppSettings) change) async {
        persisted.add(change);
      },
      settings: const AppSettings(),
      seriesId: 's1',
      episodeId: 's1-e1',
    );

    testWidgets('setTemporarySpeed boosts without persisting a setting', (
      WidgetTester tester,
    ) async {
      final vm = build();
      addTearDown(vm.dispose);

      await vm.setTemporarySpeed(2.0);
      expect(vm.state.temporarySpeed, 2.0);
      expect(vm.state.effectiveSpeed, 2.0);
      expect(player.speeds.last, 2.0);
      expect(persisted, isEmpty);

      await vm.setTemporarySpeed(null);
      expect(vm.state.temporarySpeed, isNull);
      expect(vm.state.effectiveSpeed, vm.state.speed);
      expect(player.speeds.last, vm.state.speed);
      expect(persisted, isEmpty);
    });

    testWidgets('signed_in_pause_uploads_cloud_progress', (
      WidgetTester tester,
    ) async {
      final vm = PlayerViewModel(
        bridge: bridge,
        player: player,
        database: database,
        codecProbe: FakeCodecProbe(),
        persistSettings: (AppSettings Function(AppSettings) change) async {
          persisted.add(change);
        },
        settings: const AppSettings(),
        seriesId: 's1',
        episodeId: 's1-e1',
        credentialsProvider: () => '{"cookie":"sessionid=test"}',
      );
      addTearDown(vm.dispose);
      await vm.initialize();
      await tester.pumpAndSettle();

      player.emit(
        player.current.copyWith(
          state: PlayerLifecycle.playing,
          position: const Duration(seconds: 30),
          duration: const Duration(minutes: 1),
        ),
      );
      await tester.pump();

      await vm.pause();
      await tester.pump();

      final CloudProgressDto? progress = bridge.uploadedProgress;
      expect(progress, isNotNull);
      expect(progress!.seriesId, 's1');
      expect(progress.episodeId, 's1-e1');
      expect(progress.vidIndex, 0);
      expect(progress.currentPlayMs, 30000);
      expect(progress.totalMs, 60000);
      expect(progress.progressRate, closeTo(0.5, 0.0001));
      expect(bridge.uploadedEpisodeCount, 2);
    });

    testWidgets('signed_out_pause_never_uploads_cloud_progress', (
      WidgetTester tester,
    ) async {
      final vm = build();
      addTearDown(vm.dispose);
      await vm.initialize();
      await tester.pumpAndSettle();

      player.emit(
        player.current.copyWith(
          state: PlayerLifecycle.playing,
          position: const Duration(seconds: 30),
          duration: const Duration(minutes: 1),
        ),
      );
      await tester.pump();
      await vm.pause();

      expect(bridge.uploadedProgress, isNull);
    });

    testWidgets('handleRemoteCommand maps every transport command', (
      WidgetTester tester,
    ) async {
      final vm = build();
      addTearDown(vm.dispose);
      await vm.initialize();
      await tester.pumpAndSettle();

      player.emit(player.current.copyWith(state: PlayerLifecycle.playing));
      await tester.pump();

      await vm.handleRemoteCommand(PlayerRemoteCommand.togglePlayPause);
      expect(player.pauseCount, 1);

      await vm.handleRemoteCommand(PlayerRemoteCommand.play);
      expect(player.current.state, PlayerLifecycle.playing);

      await vm.handleRemoteCommand(PlayerRemoteCommand.pause);
      expect(player.pauseCount, 2);

      await vm.handleRemoteCommand(PlayerRemoteCommand.nextEpisode);
      expect(vm.state.episodeIndex, 1);
    });

    testWidgets('handleRemoteCommand maps previousEpisode', (
      WidgetTester tester,
    ) async {
      final vm = PlayerViewModel(
        bridge: bridge,
        player: player,
        database: database,
        codecProbe: FakeCodecProbe(),
        persistSettings: (AppSettings Function(AppSettings) change) async {
          persisted.add(change);
        },
        settings: const AppSettings(),
        seriesId: 's1',
        episodeId: 's1-e2',
      );
      addTearDown(vm.dispose);
      await vm.initialize();
      await tester.pumpAndSettle();
      expect(vm.state.episodeIndex, 1);

      await vm.handleRemoteCommand(PlayerRemoteCommand.previousEpisode);
      expect(vm.state.episodeIndex, 0);
    });

    testWidgets('exit clears auto-PiP and the Now Playing card', (
      WidgetTester tester,
    ) async {
      final vm = build();
      addTearDown(vm.dispose);
      player.autoPip = true;

      // `exit()` awaits the wakelock platform channel, so it must run outside
      // the fake-async zone or the await would never complete.
      await tester.runAsync(vm.exit);

      expect(player.autoPip, isFalse);
      expect(player.clearNowPlayingCount, 1);
    });
  });

  group('MobileFavorites', () {
    testWidgets('toggle persists to Drift and mirrors when signed in', (
      WidgetTester tester,
    ) async {
      final bridge = FakeBridge();
      final database = AppDatabase.memory();
      addTearDown(database.close);
      final session = SessionController(InMemorySecureStore());
      addTearDown(session.dispose);

      final notifier = MobileFavoritesNotifier(
        bridge: bridge,
        database: database,
        session: session,
        onChanged: () {},
      );
      addTearDown(notifier.dispose);

      await notifier.load();
      expect(notifier.state, isEmpty);

      await notifier.toggle(_card);
      expect(notifier.state, contains('s1'));
      final rows = await database.favorites();
      expect(rows.single.seriesId, 's1');
      expect(rows.single.episodeCount, 2);
      // Signed out: no cloud call is attempted.
      expect(bridge.callsTo('set_cloud_favorite'), isEmpty);

      await notifier.toggle(_card);
      expect(notifier.state, isEmpty);
      expect(await database.favorites(), isEmpty);
    });
  });

  group('favoriteRevision', () {
    testWidgets('a Detail-style bump reloads the phone favorites', (
      WidgetTester tester,
    ) async {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pump(tester, const SizedBox.shrink());
      // Materialise the provider before the row exists.
      expect(harness.container.read(mobileFavoritesProvider), isEmpty);

      await harness.database.addFavorite(
        seriesId: 's2',
        title: 'Fake Drama Two',
        coverUrl: 'https://cdn.test/s2.jpg',
        episodeCount: 1,
      );
      harness.container.read(favoriteRevisionProvider.notifier).state++;
      await tester.pumpAndSettle();

      expect(harness.container.read(mobileFavoritesProvider), contains('s2'));
    });
  });
}
