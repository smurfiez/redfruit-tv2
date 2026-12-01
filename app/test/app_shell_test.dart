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
    // The Home route placeholder renders its path.
    expect(find.text('/home'), findsOneWidget);
  });

  testWidgets('D-pad right then select switches the route', (tester) async {
    await pumpApp(tester);

    // Autofocus starts on the active tab; RIGHT moves to Discover.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(find.text('/discover'), findsOneWidget);
    expect(find.text('/home'), findsNothing);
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
}
