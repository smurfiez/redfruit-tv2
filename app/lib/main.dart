// SPDX-License-Identifier: GPL-3.0-only

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'bridge/api.dart' as ffi;
import 'bridge/frb_generated.dart';
import 'core/codec_probe.dart';
import 'core/frame_stats.dart';
import 'core/orientation.dart';
import 'data/database.dart';
import 'data/secure_store.dart';
import 'data/settings_store.dart' hide AspectMode;
import 'design/liquid_glass.dart';
import 'di.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Phase 0 of the performance plan: register the UI frame-timing collector
  // exactly once, before any screen can mount the diagnostics badge.
  FrameStatsCollector.instance.start();

  // The phone UI is portrait-only by design (reels, 2:3 grids, floating tab
  // bar). Info.plist still advertises landscape so a future full-screen player
  // can opt in with its own setPreferredOrientations call.
  if (Platform.isIOS) {
    await SystemChrome.setPreferredOrientations(mobilePortraitOrientations);
  }

  // Load the Rust engine once, before any FfiBridge call can reach the wire.
  // Widget tests never call `main` and override `bridgeProvider` with
  // `FakeBridge`, so a host without the dylib stays testable.
  await _initRustEngine();

  // Mobile hosts get a larger poster budget; Android TV keeps a conservative
  // ceiling tuned for the Android 7 / 32-bit memory contract, raised a little
  // from the old 60 / 40 MiB so the detail rails and episode posters stay warm.
  if (Platform.isIOS) {
    PaintingBinding.instance.imageCache.maximumSize = 200;
    PaintingBinding.instance.imageCache.maximumSizeBytes = 120 << 20;
  } else {
    PaintingBinding.instance.imageCache.maximumSize = 80;
    PaintingBinding.instance.imageCache.maximumSizeBytes = 64 << 20;
  }

  final preferences = await SharedPreferences.getInstance();
  final probe = (Platform.isAndroid || Platform.isIOS)
      ? await const MethodChannelCodecProbe().probe()
      : CodecProbeResult.unavailable;
  final defaultGlass = Platform.isIOS
      ? GlassFidelity.liquidGlass
      : defaultGlassFidelityForApiLevel(probe.apiLevel, abi: probe.abi);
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
        secureStoreProvider.overrideWithValue(PlatformSecureStore()),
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
    if (Platform.isIOS) {
      // The Rust static library is linked into the Runner binary, so the
      // symbols live in the process image rather than a side-loaded dylib.
      await RustLib.init(
        externalLibrary: ExternalLibrary.process(iKnowHowToUseIt: true),
      );
    } else {
      await RustLib.init();
    }
    // Point the engine at a writable temp dir so the 64 MiB disk image
    // cache is actually used (on Android the fallback /data/local/tmp
    // fails with EACCES and every poster re-downloads from the CDN).
    final cacheDir = await getTemporaryDirectory();
    await ffi.init(cacheDir: cacheDir.path);
    debugPrint('redfruit: engine initialized cacheDir=${cacheDir.path}');
  } catch (error) {
    debugPrint('redfruit: Rust engine unavailable — $error');
  }
}
