// SPDX-License-Identifier: GPL-3.0-only
// Shared app-level pump: the real router tree with only the engine seams faked.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/app.dart';
import 'package:redfruit_tv/core/codec_probe.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/lan_ip.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/di.dart';

/// Pumps the real `RedfruitApp` with only the engine seams faked.
///
/// A delivery must travel through the global phone receiver and the real
/// router, so no screen is pumped directly. Tests seed and read rows through
/// `container.read(databaseProvider)`.
Future<ProviderContainer> pumpRedfruitApp(
  WidgetTester tester,
  FakeBridge bridge, {
  AppDatabase? database,
}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final AppDatabase db = database ?? AppDatabase.memory();
  if (database == null) addTearDown(db.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        bridgeProvider.overrideWithValue(bridge),
        playerControllerProvider.overrideWithValue(FakePlayerController()),
        databaseProvider.overrideWithValue(db),
        secureStoreProvider.overrideWithValue(InMemorySecureStore()),
        settingsStoreProvider.overrideWithValue(
          SettingsStore(MapSettingsPersistence()),
        ),
        codecProbeProvider.overrideWithValue(FakeCodecProbe()),
        lanIpv4Provider.overrideWith((Ref ref) async => '192.168.1.20'),
      ],
      child: const RedfruitApp(),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(RedfruitApp)));
}
