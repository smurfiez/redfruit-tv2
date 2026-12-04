// SPDX-License-Identifier: GPL-3.0-only
// Shell navigation, D-pad focus flow and live theme/locale switching.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/app.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/design/glass_pill_bar.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';
import 'package:redfruit_tv/di.dart';
import 'package:redfruit_tv/features/discover/discover_screen.dart';
import 'package:redfruit_tv/features/home/home_screen.dart';
import 'package:redfruit_tv/features/ranking/ranking_screen.dart';
import 'package:redfruit_tv/features/settings/settings_screen.dart';

void main() {
  late AppDatabase database;

  setUp(() => database = AppDatabase.memory());
  tearDown(() => database.close());

  Future<ProviderContainer> pumpApp(WidgetTester tester) async {
    // A 10-foot surface: 1280x720 logical pixels, like a TV panel.
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final settingsStore = SettingsStore(MapSettingsPersistence());
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          bridgeProvider.overrideWithValue(FakeBridge()),
          playerControllerProvider.overrideWithValue(FakePlayerController()),
          databaseProvider.overrideWithValue(database),
          secureStoreProvider.overrideWithValue(InMemorySecureStore()),
          settingsStoreProvider.overrideWithValue(settingsStore),
        ],
        child: const RedfruitApp(),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(RedfruitApp)));
  }

  /// Focus the Discover tab through the pill bar and wait for its first load.
  Future<void> openDiscover(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverScreen), findsOneWidget);
  }

  /// Put D-pad focus on a poster card, out of the Discover header.
  void focusDiscoverCard(WidgetTester tester, String id) {
    final Finder focus = find
        .descendant(
          of: find.byKey(ValueKey<String>('discover-card-$id')),
          matching: find.byType(Focus),
        )
        .first;
    tester.widget<Focus>(focus).focusNode!.requestFocus();
  }

  testWidgets('starts on /home with the five primary tabs', (tester) async {
    await pumpApp(tester);

    expect(find.byType(GlassPillNavBar), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-home')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-discover')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-rankings')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-search')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-library')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-account')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-settings')), findsOneWidget);
    // The Home tab renders the real carousel screen.
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('D-pad right then select switches the route', (tester) async {
    await pumpApp(tester);

    // The Home carousel autofocuses its hero, so walk focus back up to the
    // pill bar, then RIGHT moves to Discover and SELECT follows it.
    Focus.of(
      tester.element(
        find.descendant(
          of: find.byKey(const ValueKey<String>('nav-home')),
          matching: find.byType(Text),
        ),
      ),
    ).requestFocus();
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(find.byType(DiscoverScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
  });

  testWidgets('down leaves the nav bar for the content region', (tester) async {
    await pumpApp(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();

    final focus = tester.binding.focusManager.primaryFocus;
    expect(focus, isNotNull);
    expect(
      focus!.context?.findAncestorWidgetOfExactType<GlassPillNavBar>(),
      isNull,
      reason: 'DOWN must move focus out of the pill bar into the page',
    );
  });

  testWidgets(
    'UP from Home hero escapes to GlassPillNavBar and navigates tabs',
    (tester) async {
      await pumpApp(tester);

      // Home autofocuses the hero card.
      expect(tester.binding.focusManager.primaryFocus?.debugLabel, 'home-hero');

      // DOWN on the hero is a deliberate no-op: the action capsule is gone, so a
      // hero press opens fullscreen playback instead of moving focus.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(tester.binding.focusManager.primaryFocus?.debugLabel, 'home-hero');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      final navFocus = tester.binding.focusManager.primaryFocus;
      expect(
        navFocus?.context?.findAncestorWidgetOfExactType<GlassPillNavBar>(),
        isNotNull,
      );

      // DOWN returns directly to the Home hero card.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(tester.binding.focusManager.primaryFocus?.debugLabel, 'home-hero');

      // UP back to nav bar, then RIGHT -> SELECT switches to Discover.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(find.byType(DiscoverScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
    },
  );

  testWidgets('locale and theme switch live', (tester) async {
    final container = await pumpApp(tester);

    expect(find.text('Home'), findsWidgets);
    await container.read(settingsProvider.notifier).setLocale('zh');
    await tester.pumpAndSettle();
    expect(find.text('首页'), findsWidgets);
    expect(find.text('Home'), findsNothing);

    await container
        .read(settingsProvider.notifier)
        .setTheme(AppThemePreset.daylight);
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(Scaffold).first);
    expect(RedfruitTokens.of(context).preset, AppThemePreset.daylight);
    expect(Theme.of(context).brightness, Brightness.light);
  });

  testWidgets(
    'UP escapes to GlassPillNavBar across Discover, Rankings and Settings',
    (tester) async {
      await pumpApp(tester);

      // Move up to nav bar from Home hero.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();

      // Switch to Discover (`RIGHT` -> `SELECT`).
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(DiscoverScreen), findsOneWidget);

      Future<void> escapeUpToNavBar() async {
        for (var i = 0; i < 4; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pumpAndSettle();
          final inNav =
              tester.binding.focusManager.primaryFocus?.context
                  ?.findAncestorWidgetOfExactType<GlassPillNavBar>() !=
              null;
          if (inNav) return;
        }
        fail('UP did not reach GlassPillNavBar within 4 presses');
      }

      // `DOWN` into Discover content, then `UP` back to GlassPillNavBar.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(
        tester.binding.focusManager.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<GlassPillNavBar>(),
        isNull,
      );
      await escapeUpToNavBar();

      // Switch to Rankings (`RIGHT` -> `SELECT`).
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(RankingScreen), findsOneWidget);

      // `DOWN` into Rankings, then `UP` back to GlassPillNavBar.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(
        tester.binding.focusManager.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<GlassPillNavBar>(),
        isNull,
      );
      await escapeUpToNavBar();

      // Move right across Search, Library, Account to Settings (`4x RIGHT` -> `SELECT`).
      for (var i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);

      // `DOWN` into Settings, then `UP` back to GlassPillNavBar.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(
        tester.binding.focusManager.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<GlassPillNavBar>(),
        isNull,
      );
      await escapeUpToNavBar();
    },
  );

  /// Captures `SystemNavigator.pop()` calls on `flutter/platform` so tests can
  /// assert whether the shell actually exits without closing the app for real.
  List<Object?> capturePlatformPops(WidgetTester tester) {
    final pops = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      SystemChannels.platform.name,
      (ByteData? message) async {
        pops.add(message);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMessageHandler(
        SystemChannels.platform.name,
        null,
      ),
    );
    return pops;
  }

  testWidgets('back on a non-home tab returns to home and does not exit', (
    tester,
  ) async {
    await pumpApp(tester);
    final pops = capturePlatformPops(tester);

    // Walk focus to the nav bar and switch to Discover.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);

    // Back from Discover returns to /home instead of leaving the app.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(DiscoverScreen), findsNothing);
    expect(pops, isEmpty, reason: 'Back on a non-home tab must not exit');
  });

  testWidgets('back on home shows exit hint and second back exits', (
    tester,
  ) async {
    await pumpApp(tester);
    final pops = capturePlatformPops(tester);

    expect(find.byKey(const ValueKey<String>('shell-exit-hint')), findsNothing);

    // First Back on /home arms the exit hint, it does not exit.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('shell-exit-hint')),
      findsOneWidget,
    );
    expect(pops, isEmpty);

    // Second Back within the 2s window quits the app.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(pops, hasLength(1), reason: 'Second Back within 2s must exit');
    expect(find.byKey(const ValueKey<String>('shell-exit-hint')), findsNothing);
  });

  testWidgets('one Back press reaches both channels and still only arms hint', (
    tester,
  ) async {
    await pumpApp(tester);
    final pops = capturePlatformPops(tester);

    // Android can report the same physical Back twice: as a remote key event
    // handled by the shell, and as a platform pop routed through PopScope.
    // Both describe one press, so the app must not quit on the first one.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('shell-exit-hint')),
      findsOneWidget,
    );
    expect(pops, isEmpty, reason: 'One physical press must never quit');

    // A genuine second press still quits.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(pops, hasLength(1));
  });

  testWidgets('leaving home while hint is armed resets the exit window', (
    tester,
  ) async {
    await pumpApp(tester);
    final pops = capturePlatformPops(tester);

    // Arm the hint on /home.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('shell-exit-hint')),
      findsOneWidget,
    );

    // Navigate away: UP to the nav bar, RIGHT + SELECT to Discover.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverScreen), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('shell-exit-hint')), findsNothing);

    // Back from Discover returns home; the old window must be cleared.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);

    // Next Back re-arms the hint instead of exiting instantly.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('shell-exit-hint')),
      findsOneWidget,
    );
    expect(pops, isEmpty, reason: 'Stale exit window must not quit the app');
  });

  testWidgets('back on discover with grid focus keeps the tab and returns focus', (
    tester,
  ) async {
    await pumpApp(tester);
    final pops = capturePlatformPops(tester);
    await openDiscover(tester);

    focusDiscoverCard(tester, 's1');
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // Discover consumes the press: it scrolls up and returns focus to the rail.
    expect(find.byType(DiscoverScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    final FocusNode? primary = tester.binding.focusManager.primaryFocus;
    expect(primary?.debugLabel, startsWith('discover-genre'));
    expect(pops, isEmpty, reason: 'Consumed Back must not leave the app');

    // Now that the header owns focus, the next Back returns Home.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(DiscoverScreen), findsNothing);
    expect(pops, isEmpty);
  });

  testWidgets('back on discover with header focus returns home', (
    tester,
  ) async {
    await pumpApp(tester);
    final pops = capturePlatformPops(tester);
    await openDiscover(tester);

    // The genre rail autofocuses, so the header already owns focus.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(DiscoverScreen), findsNothing);
    expect(pops, isEmpty, reason: 'Back on a tab must not exit the app');
  });
}
