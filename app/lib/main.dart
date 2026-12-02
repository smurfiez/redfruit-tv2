// SPDX-License-Identifier: GPL-3.0-only

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'bridge/frb_generated.dart';
import 'core/codec_probe.dart';
import 'data/database.dart';
import 'data/secure_store.dart';
import 'data/settings_store.dart';
import 'di.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Load the Rust engine once, before any FfiBridge call can reach the wire.
  // Widget tests never call `main` and override `bridgeProvider` with
  // `FakeBridge`, so a host without the dylib stays testable.
  await _initRustEngine();

  // Android 7 memory contract: a 60-entry / 40 MiB image cache ceiling.
  PaintingBinding.instance.imageCache.maximumSize = 60;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 40 << 20;

  final preferences = await SharedPreferences.getInstance();
  final probe = Platform.isAndroid
      ? await const MethodChannelCodecProbe().probe()
      : CodecProbeResult.unavailable;
  final defaultGlass = defaultGlassFidelityForApiLevel(probe.apiLevel);
  final support = await getApplicationSupportDirectory();
  final database = AppDatabase(
    NativeDatabase.createInBackground(
      File(p.join(support.path, 'redfruit.sqlite')),
    ),
  );

  runApp(
    ProviderScope(
      overrides: <Override>[
        databaseProvider.overrideWithValue(database),
        secureStoreProvider.overrideWithValue(AndroidSecureStore()),
        settingsStoreProvider.overrideWithValue(
          SettingsStore(
            SharedPreferencesPersistence(preferences),
            defaultGlassFidelity: defaultGlass,
          ),
        ),
      ],
      child: const RedfruitApp(),
    ),
  );
}

/// Initializes the generated FRB bindings without taking the whole app down
/// when the native library is absent (desktop development, widget tests).
Future<void> _initRustEngine() async {
  try {
    await RustLib.init();
  } catch (error) {
    debugPrint('redfruit: Rust engine unavailable — $error');
  }
}
