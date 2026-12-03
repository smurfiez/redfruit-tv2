// SPDX-License-Identifier: GPL-3.0-only
// Shared widget-test harness: 10-foot surface, fake seams, navigation capture.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:redfruit_tv/core/codec_probe.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/form_factor.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';
import 'package:redfruit_tv/di.dart';
import 'package:redfruit_tv/l10n/app_localizations.dart';

/// Pumps one screen at 1280x720 with every seam faked and records navigation.
///
/// Any `context.go` / `context.push` to a route other than the screen itself is
/// captured in [navigations] (with its query string) and rendered as a stub, so
/// a test can assert the exact destination without building the whole app.
class TestHarness {
  TestHarness({
    FakeBridge? bridge,
    FakePlayerController? player,
    AppDatabase? database,
    SecureStore? secureStore,
    Map<String, Object>? preferences,
    FakeCodecProbe? codecProbe,
    List<Override> extraOverrides = const <Override>[],
    this.locale = 'en',
    this.formFactor = AppFormFactor.tv,
  }) : bridge = bridge ?? FakeBridge(),
       player = player ?? FakePlayerController(),
       database = database ?? AppDatabase.memory(),
       secureStore = secureStore ?? InMemorySecureStore(),
       settingsStore = SettingsStore(MapSettingsPersistence(preferences)),
       codecProbe = codecProbe ?? FakeCodecProbe(),
       extraOverrides = List<Override>.of(extraOverrides);

  final FakeBridge bridge;
  final FakePlayerController player;
  final AppDatabase database;
  final SecureStore secureStore;
  final SettingsStore settingsStore;
  final FakeCodecProbe codecProbe;
  final List<Override> extraOverrides;
  final String locale;

  /// Which shell the pumped screen believes it runs in. Defaults to [tv] so
  /// every existing 10-foot test is unchanged.
  final AppFormFactor formFactor;

  late ProviderContainer container;

  /// The widget rendered by the root route; [show] swaps it (and disposes the
  /// previous screen, which is how dispose-safety is tested).
  final ValueNotifier<Widget> screenSlot = ValueNotifier<Widget>(
    const SizedBox.shrink(),
  );

  /// Every route the screen navigated to, in order.
  final List<Uri> navigations = <Uri>[];

  Uri? get lastLocation => navigations.isEmpty ? null : navigations.last;

  String? get lastPath => lastLocation?.path;

  Map<String, String> get lastQuery =>
      lastLocation?.queryParameters ?? const <String, String>{};

  /// Whether the screen navigated to [path] at any point.
  bool navigatedTo(String path) =>
      navigations.any((Uri uri) => uri.path == path);

  List<Override> get overrides => <Override>[
    bridgeProvider.overrideWithValue(bridge),
    playerControllerProvider.overrideWithValue(player),
    databaseProvider.overrideWithValue(database),
    secureStoreProvider.overrideWithValue(secureStore),
    settingsStoreProvider.overrideWithValue(settingsStore),
    codecProbeProvider.overrideWithValue(codecProbe),
    formFactorProvider.overrideWithValue(formFactor),
    ...extraOverrides,
  ];

  /// Pumps [screen] and settles every animation.
  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(1280, 720),
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    addTearDown(database.close);

    final router = GoRouter(
      initialLocation: '/screen',
      routes: <RouteBase>[
        GoRoute(
          path: '/screen',
          builder: (context, state) => ValueListenableBuilder<Widget>(
            valueListenable: screenSlot,
            builder: (context, child, _) => child,
          ),
        ),
        GoRoute(path: '/:first', builder: (context, state) => _capture(state)),
        GoRoute(
          path: '/:first/:second',
          builder: (context, state) => _capture(state),
        ),
        GoRoute(
          path: '/:first/:second/:third',
          builder: (context, state) => _capture(state),
        ),
      ],
    );
    addTearDown(router.dispose);
    addTearDown(screenSlot.dispose);

    container = ProviderContainer(overrides: overrides);
    addTearDown(container.dispose);

    screenSlot.value = screen;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: RedfruitTokens.themeData(AppThemePreset.midnight),
          routerConfig: router,
          locale: Locale(locale),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  /// Pumps [screen] at iPhone 16 Pro logical size (393x852).
  ///
  /// Pair with `TestHarness(formFactor: AppFormFactor.mobile)` when the screen
  /// reads the form factor.
  Future<void> pumpMobile(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(393, 852),
    bool settle = true,
  }) {
    return pump(tester, screen, size: size, settle: settle);
  }

  /// Replaces the pumped screen, disposing the previous one.
  Future<void> show(WidgetTester tester, Widget next) async {
    screenSlot.value = next;
    await tester.pumpAndSettle();
  }

  /// Advances fake time, then settles.
  Future<void> advance(WidgetTester tester, Duration duration) async {
    await tester.pump(duration);
    await tester.pumpAndSettle();
  }

  /// Sends one remote key and settles.
  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Widget _capture(GoRouterState state) {
    navigations.add(state.uri);
    return Scaffold(
      body: Center(
        child: Text(
          state.uri.toString(),
          key: const ValueKey<String>('navigation-target'),
        ),
      ),
    );
  }
}
