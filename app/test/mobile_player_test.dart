// SPDX-License-Identifier: GPL-3.0-only
// Phone fullscreen player: gestures, sheets, PiP and remote transport.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/form_factor.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/data/settings_store.dart' as store;
import 'package:redfruit_tv/features/mobile/player/mobile_player_screen.dart';
import 'package:redfruit_tv/features/player/player_viewmodel.dart';

import 'support/harness.dart';

// --- Keys ---------------------------------------------------------------------

const ValueKey<String> _hud = ValueKey<String>('mobile-player-hud');
const ValueKey<String> _gestures = ValueKey<String>('mobile-player-gestures');
const ValueKey<String> _boost = ValueKey<String>('mobile-player-speed-boost');
const ValueKey<String> _banner = ValueKey<String>(
  'mobile-player-episode-banner',
);

/// Middle of the 393x852 phone frame: free of every HUD band.
const Offset _middle = Offset(196, 420);

/// Same backend, but claiming Picture-in-Picture support.
class _PipPlayerController extends FakePlayerController {
  @override
  bool get supportsPip => true;
}

Future<TestHarness> _pumpPlayer(
  WidgetTester tester, {
  TestHarness? harness,
}) async {
  final test = harness ?? TestHarness(formFactor: AppFormFactor.mobile);
  await test.pumpMobile(
    tester,
    const MobilePlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
  );
  return test;
}

/// Pushes one live snapshot, exactly like a native backend would.
void _emitPlaying(
  TestHarness harness, {
  Duration position = const Duration(seconds: 30),
  Duration duration = const Duration(seconds: 60),
}) {
  harness.player.emit(
    PlayerSnapshot(
      state: PlayerLifecycle.playing,
      position: position,
      duration: duration,
      videoSize: const Size(1920, 1080),
    ),
  );
}

double _hudOpacity(WidgetTester tester) =>
    tester.widget<AnimatedOpacity>(find.byKey(_hud)).opacity;

/// Taps the picture. A single tap only resolves after the double-tap window.
Future<void> _tapPicture(
  WidgetTester tester, [
  Offset position = _middle,
]) async {
  await tester.tapAt(position);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

Future<void> _showHud(WidgetTester tester) async {
  await _tapPicture(tester);
  expect(_hudOpacity(tester), 1);
}

/// Forces a target platform for one test and restores it afterwards.
void _forceTargetPlatform(TargetPlatform platform) {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

/// Drags the settings sheet up until [finder] is built, then reveals it.
///
/// Bottom-of-sheet pills sit beyond the ListView cache, so a bare
/// `ensureVisible` cannot see them until the sheet has scrolled.
Future<void> _scrollSheetUntilVisible(
  WidgetTester tester,
  Finder finder,
) async {
  for (var attempt = 0; attempt < 20; attempt++) {
    if (finder.evaluate().isNotEmpty) break;
    await tester.drag(find.byType(ListView).first, const Offset(0, -320));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

/// Scrolls the settings sheet to [key], then taps it.
Future<void> _tapSheetPill(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey<String>(key));
  await _scrollSheetUntilVisible(tester, finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Taps a quick-sheet pill, scrolling the (narrow-screen) strip if needed.
Future<void> _tapPill(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('single tap reveals the HUD, a second tap hides it', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();

    expect(harness.player.opens.single.url, contains('fake-stream-1'));
    expect(_hudOpacity(tester), 0);

    await _tapPicture(tester);
    expect(_hudOpacity(tester), 1);

    await _tapPicture(tester);
    expect(_hudOpacity(tester), 0);
  });

  testWidgets('double tap on the left/right thirds seeks back/forward 10s', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();

    // 40/393 = 10% -> replay.
    await tester.tapAt(const Offset(40, 420));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(40, 420));
    await tester.pumpAndSettle();
    expect(harness.player.seeks.last, const Duration(seconds: 20));

    // 353/393 = 90% -> forward, from the position the fake now reports.
    await tester.tapAt(const Offset(353, 420));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(353, 420));
    await tester.pumpAndSettle();
    expect(harness.player.seeks.last, const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('long press boosts to 2x and restores without persisting', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();
    expect(harness.player.speeds, <double>[1.0]);

    final gesture = await tester.startGesture(_middle);
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byKey(_boost), findsOneWidget);
    expect(harness.player.speeds.last, 2.0);
    // A boost is transient: the stored default never moves.
    expect(harness.container.read(store.settingsProvider).defaultSpeed, 1.0);

    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.byKey(_boost), findsNothing);
    expect(harness.player.speeds.last, 1.0);
    expect(harness.container.read(store.settingsProvider).defaultSpeed, 1.0);
  });

  testWidgets('vertical swipe switches to the next episode once', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();
    expect(harness.player.opens, hasLength(1));

    await tester.drag(find.byKey(_gestures), const Offset(0, -700));
    await tester.pumpAndSettle();

    // One proxy resolve per swipe: `onPageChanged` fires exactly once.
    expect(harness.player.opens, hasLength(2));
    expect(harness.player.opens.last.url, contains('fake-stream-2'));
    expect(harness.player.opens.last.url, isNot(contains('fake-stream-1')));
    // The HUD is away, so the switch announces itself with a banner.
    expect(find.byKey(_banner), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(find.byKey(_banner), findsNothing);
  });

  testWidgets('episodes sheet opens and applies the picked episode', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();
    await _showHud(tester);

    await _tapPill(tester, 'mobile-player-episodes-btn');
    expect(find.text('Episodes'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('mobile-player-episode-1')),
    );
    await tester.pumpAndSettle();

    expect(harness.player.opens, hasLength(2));
    expect(harness.player.opens.last.url, contains('fake-stream-2'));
    expect(find.text('Episodes'), findsNothing);
  });

  testWidgets('settings sheet applies speed and quality changes', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();
    await _showHud(tester);

    await _tapPill(tester, 'mobile-player-speed-btn');

    await tester.tap(
      find.byKey(const ValueKey<String>('mobile-player-speed-chip-1.5')),
    );
    await tester.pumpAndSettle();
    expect(harness.player.speeds.last, 1.5);
    expect(harness.container.read(store.settingsProvider).defaultSpeed, 1.5);

    await tester.tap(
      find.byKey(const ValueKey<String>('mobile-player-quality-chip-720')),
    );
    await tester.pumpAndSettle();
    // `switchQuality` resolves a fresh proxy for the lower rendition.
    expect(harness.bridge.callsTo('start_stream_proxy'), hasLength(2));
    expect(
      harness.bridge.callsTo('start_stream_proxy').last.args['maxQuality'],
      720,
    );
  });

  testWidgets('PiP button asks the backend to float', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness(
      formFactor: AppFormFactor.mobile,
      player: _PipPlayerController(),
    );
    await _pumpPlayer(tester, harness: harness);
    await tester.pumpAndSettle();

    // PiP is only offered when the backend claims support.
    expect(
      find.byKey(const ValueKey<String>('mobile-player-pip')),
      findsOneWidget,
    );
    await _showHud(tester);
    await tester.tap(find.byKey(const ValueKey<String>('mobile-player-pip')));
    await tester.pumpAndSettle();

    expect(harness.player.enterPipCount, 1);
  });

  testWidgets('a remote next-episode command advances the episode', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();
    expect(harness.player.opens, hasLength(1));

    harness.player.emitRemoteCommand(PlayerRemoteCommand.nextEpisode);
    await tester.pumpAndSettle();

    expect(harness.player.opens, hasLength(2));
    expect(harness.player.opens.last.url, contains('fake-stream-2'));
  });

  testWidgets('Now Playing is published with loopback art and not spammed', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();

    expect(harness.player.nowPlayingUpdates, isNotEmpty);
    final published = harness.player.nowPlayingUpdates.last;
    expect(published['title'], 'Fake Drama One');
    expect(published['artworkLocalUrl'], contains('127.0.0.1'));
    expect(published['playing'], isTrue);
    // Auto-PiP is armed once playback is live (Home keeps it off).
    expect(harness.player.autoPip, isTrue);

    // 4 Hz position ticks must not become 4 Hz MethodChannel calls.
    final before = harness.player.nowPlayingUpdates.length;
    for (var tick = 1; tick <= 8; tick++) {
      _emitPlaying(
        harness,
        position:
            const Duration(seconds: 30) + Duration(milliseconds: 250 * tick),
      );
      await tester.pump(const Duration(milliseconds: 260));
    }
    expect(harness.player.nowPlayingUpdates.length, before);
  });

  testWidgets('the HUD hides itself 5s into playback', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();
    await _showHud(tester);

    await tester.pump(const Duration(seconds: 4));
    expect(_hudOpacity(tester), 1);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(_hudOpacity(tester), 0);
  });

  testWidgets('chrome fits the smallest and largest phones without overflow', (
    WidgetTester tester,
  ) async {
    for (final Size size in const <Size>[Size(375, 667), Size(440, 956)]) {
      final harness = TestHarness(formFactor: AppFormFactor.mobile);
      await harness.pumpMobile(
        tester,
        const MobilePlayerScreen(seriesId: 's1', episodeId: 's1-e1'),
        size: size,
      );
      _emitPlaying(harness);
      await tester.pumpAndSettle();
      await _showHud(tester);
      await _tapPill(tester, 'mobile-player-quality-btn');
      expect(
        find.byKey(const ValueKey<String>('mobile-player-danmaku-toggle')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      // Dismiss the sheet before the next size rebuilds the tree.
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    'a reel muted on Home shows muted and can be unmuted in the player',
    (WidgetTester tester) async {
      final player = FakePlayerController()..muted = true;
      final harness = TestHarness(
        formFactor: AppFormFactor.mobile,
        player: player,
      );
      await _pumpPlayer(tester, harness: harness);
      _emitPlaying(harness);
      await tester.pumpAndSettle();

      await _showHud(tester);
      expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('mobile-player-mute')),
      );
      await tester.pumpAndSettle();

      expect(player.muted, isFalse);
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
    },
  );

  testWidgets('mobile_fullscreen_preloads_next_episode_after_steady_playback', (
    WidgetTester tester,
  ) async {
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();

    // Steady but not yet past the delay: nothing preloaded yet.
    expect(harness.bridge.callCount('preload_streams_proxy'), 0);

    await harness.advance(tester, PlayerViewModel.prewarmDelay);

    expect(harness.bridge.preloadedVideoIds, <String>['s1-e2']);
    final preload = harness.bridge.callsTo('preload_streams_proxy').single;
    expect(preload.args['videoIds'], <String>['s1-e2']);
    expect(preload.args['maxHeight'], 1080);
  });

  testWidgets('settings sheet shows backend and decode mode on Android', (
    WidgetTester tester,
  ) async {
    _forceTargetPlatform(TargetPlatform.android);
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    harness.player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 30),
        duration: Duration(seconds: 60),
        videoSize: Size(1920, 1080),
        decoderName: 'c2.android.hevc.decoder',
      ),
    );
    await tester.pumpAndSettle();
    await _showHud(tester);

    await _tapPill(tester, 'mobile-player-speed-btn');

    // Backend first: with the fake probe MPV keeps HEVC capable, so no
    // stream restart races the decode-mode tap that follows.
    await _tapSheetPill(tester, 'mobile-player-backend-chip-mpv');
    expect(
      harness.container.read(store.settingsProvider).playerBackend,
      store.PlayerBackend.mpv,
    );

    await _tapSheetPill(tester, 'mobile-player-decode-chip-software');
    expect(
      harness.container.read(store.settingsProvider).decodeMode,
      store.DecodeMode.software,
    );
    expect(harness.player.decodeModes, contains(store.DecodeMode.software));

    final caption = find.byKey(
      const ValueKey<String>('mobile-player-active-decoder'),
    );
    await _scrollSheetUntilVisible(tester, caption);
    expect(caption, findsOneWidget);
    expect(
      find.text('Active Decoder: c2.android.hevc.decoder'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings sheet hides backend and decode mode on iOS', (
    WidgetTester tester,
  ) async {
    _forceTargetPlatform(TargetPlatform.iOS);
    final harness = await _pumpPlayer(tester);
    _emitPlaying(harness);
    await tester.pumpAndSettle();
    await _showHud(tester);

    await _tapPill(tester, 'mobile-player-speed-btn');

    // Scroll to the last section so the whole sheet has been built.
    final sleepChip = find.byKey(
      const ValueKey<String>('mobile-player-sleep-chip-off'),
    );
    await _scrollSheetUntilVisible(tester, sleepChip);

    // Drag past the last section too, so anything below the sleep timer
    // would have been built by now if it existed.
    for (var attempt = 0; attempt < 3; attempt++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -320));
      await tester.pumpAndSettle();
    }

    expect(
      find.byKey(const ValueKey<String>('mobile-player-backend-chip-exo')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('mobile-player-backend-chip-mpv')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('mobile-player-decode-chip-auto')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('mobile-player-decode-chip-software')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('mobile-player-active-decoder')),
      findsNothing,
    );
    expect(
      harness.container.read(store.settingsProvider).playerBackend,
      store.PlayerBackend.exo,
    );
    expect(tester.takeException(), isNull);
  });
}
