// SPDX-License-Identifier: GPL-3.0-only
// Settings: theme, glass, quality and language apply live and persist.

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/design/liquid_glass.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';
import 'package:redfruit_tv/features/settings/settings_screen.dart';

import 'support/harness.dart';

void main() {
  testWidgets(
    'settings_theme_glass_quality_language_changes_persist_and_apply_live',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.pump(tester, const SettingsScreen());

      // Appearance → Daylight repaints this screen light immediately.
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-theme-daylight')),
      );
      await tester.pumpAndSettle();
      expect(
        h.container.read(settingsProvider).themePreset,
        AppThemePreset.daylight,
      );
      final BuildContext railContext = tester.element(
        find.byKey(const ValueKey<String>('settings-rail')),
      );
      expect(Theme.of(railContext).brightness, Brightness.light);
      expect(RedfruitTokens.of(railContext).preset, AppThemePreset.daylight);

      // Appearance → glass tier.
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-glass-frostedLite')),
      );
      await tester.pumpAndSettle();
      expect(
        h.container.read(settingsProvider).glassFidelity,
        GlassFidelity.frostedLite,
      );

      // Playback → default quality.
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-playback')),
      );
      await tester.pumpAndSettle();
      final Finder quality720 = find.byKey(
        const ValueKey<String>('settings-quality-720'),
      );
      await tester.ensureVisible(quality720);
      await tester.pumpAndSettle();
      await tester.tap(quality720);
      await tester.pumpAndSettle();
      expect(h.container.read(settingsProvider).defaultQuality, 720);
      expect(find.text('720p'), findsOneWidget);

      // Language → Chinese re-localizes every visible label.
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-language')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-locale-zh')),
      );
      await tester.pumpAndSettle();
      expect(h.container.read(settingsProvider).localeOverride, 'zh');
      expect(find.text('设置'), findsOneWidget);

      // Every change reached the settings store.
      final AppSettings persisted = h.settingsStore.load();
      expect(persisted.themePreset, AppThemePreset.daylight);
      expect(persisted.glassFidelity, GlassFidelity.frostedLite);
      expect(persisted.defaultQuality, 720);
      expect(persisted.localeOverride, 'zh');

      await h.show(tester, const SizedBox.shrink());
    },
  );

  testWidgets(
    'settings_storage_and_diagnostics_panes_work_without_a_mac',
    (WidgetTester tester) async {
      final h = TestHarness();
      h.bridge.cacheBytes = 3 * 1024 * 1024;
      h.bridge.coverCacheBytes = 2 * 1024 * 1024;
      await h.pump(tester, const SettingsScreen());

      // Storage & Cache reads both sizes; clearing video cache must not touch
      // the persistent cover cache.
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-storage')),
      );
      await tester.pumpAndSettle();
      expect(find.text('3.0 MB'), findsOneWidget);
      expect(find.text('2.0 MB'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-clear-cache')),
      );
      await tester.pumpAndSettle();
      expect(find.text('0.0 MB'), findsOneWidget);
      expect(find.text('2.0 MB'), findsOneWidget);
      expect(h.bridge.callCount('clear_image_cache'), 1);
      expect(h.bridge.callCount('clearCoverCache'), 0);

      // The dedicated cover button clears only the cover cache.
      final Finder clearCover = find.byKey(
        const ValueKey<String>('settings-clear-cover-cache'),
      );
      await tester.ensureVisible(clearCover);
      await tester.pumpAndSettle();
      await tester.tap(clearCover);
      await tester.pumpAndSettle();
      expect(h.bridge.callCount('clearCoverCache'), 1);
      expect(find.text('0.0 MB'), findsNWidgets(2));
      expect(h.bridge.coverCacheBytes, 0);

      // Diagnostics reports the platform facts of this device.
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-diagnostics')),
      );
      await tester.pumpAndSettle();
      expect(find.text('API 24'), findsOneWidget);
      expect(find.text('armeabi-v7a'), findsOneWidget);
      expect(find.text('Media3 ExoPlayer (Auto)'), findsOneWidget);
      expect(find.text('OMX.MTK.VIDEO.DECODER.HEVC'), findsOneWidget);
      expect(find.text('fake-device'), findsOneWidget);

      final Finder probe = find.byKey(
        const ValueKey<String>('diagnostics-health-probe'),
      );
      await tester.ensureVisible(probe);
      await tester.pumpAndSettle();
      await tester.tap(probe);
      await tester.pumpAndSettle();
      expect(h.bridge.callCount('ping'), greaterThanOrEqualTo(1));
      expect(find.textContaining('ping ok'), findsOneWidget);

      final Finder reregister = find.byKey(
        const ValueKey<String>('diagnostics-reregister'),
      );
      await tester.ensureVisible(reregister);
      await tester.pumpAndSettle();
      await tester.tap(reregister);
      await tester.pumpAndSettle();
      expect(h.bridge.callCount('reset_device_identity'), 1);
      expect(find.text('fake-device-next'), findsOneWidget);

      // About shows the engine-reported version and the disclaimer verbatim.
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-about')),
      );
      await tester.pumpAndSettle();
      expect(find.text('0.1.0-test'), findsOneWidget);
      expect(
        find.text(
          'This is an unofficial client. All content remains the property of its rights holders.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings_playback_toggles_reachable_down_from_1080p',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.pump(tester, const SettingsScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-playback')),
      );
      await tester.pumpAndSettle();

      // Start on 1080p quality chip (rightmost chip in Quality row).
      final Finder quality1080 = find.byKey(
        const ValueKey<String>('settings-quality-1080'),
      );
      tester
          .widget<Focus>(
            find
                .descendant(of: quality1080, matching: find.byType(Focus))
                .first,
          )
          .focusNode!
          .requestFocus();
      await tester.pumpAndSettle();

      final expectedKeys = <String>[
        'settings-toggle-auto-downgrade',
        'settings-toggle-home-autoplay',
        'settings-toggle-auto-next',
        'settings-toggle-cross-season',
        'settings-toggle-progress-strip',
      ];
      for (final key in expectedKeys) {
        await h.press(tester, LogicalKeyboardKey.arrowDown);
        final primary = tester.binding.focusManager.primaryFocus;
        expect(
          tester.widget<Focus>(find.byKey(ValueKey<String>(key))).focusNode,
          same(primary),
          reason: 'DOWN must land on $key without skipping',
        );
        await h.press(tester, LogicalKeyboardKey.select);
      }

      final after = h.container.read(settingsProvider);
      expect(after.autoDowngradeQuality, isFalse);
      expect(after.homeAutoPlay, isFalse);
      expect(after.autoNextEpisode, isFalse);
      expect(after.crossSeasonAutoPlay, isTrue);
      expect(after.persistentProgressStrip, isTrue);

      // DOWN from Persistent Progress Strip lands on Speed, UP returns to it.
      await h.press(tester, LogicalKeyboardKey.arrowDown);
      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        isNot('settings-toggle-progress-strip'),
      );
      await h.press(tester, LogicalKeyboardKey.arrowUp);
      expect(
        tester.widget<Focus>(
          find.byKey(const ValueKey<String>('settings-toggle-progress-strip')),
        ).focusNode,
        same(tester.binding.focusManager.primaryFocus),
      );
    },
  );

  testWidgets(
    'settings_search_system_ime_toggle_persists',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.pump(tester, const SettingsScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-search')),
      );
      await tester.pumpAndSettle();

      final Finder toggle = find.byKey(
        const ValueKey<String>('settings-toggle-search-system-ime'),
      );
      expect(toggle, findsOneWidget);
      expect(h.settingsStore.load().searchUseSystemIme, isFalse);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(h.container.read(settingsProvider).searchUseSystemIme, isTrue);
      expect(h.settingsStore.load().searchUseSystemIme, isTrue);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(h.container.read(settingsProvider).searchUseSystemIme, isFalse);
      expect(h.settingsStore.load().searchUseSystemIme, isFalse);

      await h.show(tester, const SizedBox.shrink());
    },
  );

  testWidgets(
    'settings_player_backend_and_decode_mode_persist_and_show_in_diagnostics',
    (WidgetTester tester) async {
      final h = TestHarness();
      await h.pump(tester, const SettingsScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-playback')),
      );
      await tester.pumpAndSettle();

      final Finder mpv = find.byKey(
        const ValueKey<String>('settings-player-backend-mpv'),
      );
      expect(mpv, findsOneWidget);
      await tester.ensureVisible(mpv);
      await tester.pumpAndSettle();
      await tester.tap(mpv);
      await tester.pumpAndSettle();
      expect(
        h.container.read(settingsProvider).playerBackend,
        PlayerBackend.mpv,
      );
      expect(h.settingsStore.load().playerBackend, PlayerBackend.mpv);

      final Finder software = find.byKey(
        const ValueKey<String>('settings-decode-mode-software'),
      );
      expect(software, findsOneWidget);
      await tester.ensureVisible(software);
      await tester.pumpAndSettle();
      await tester.tap(software);
      await tester.pumpAndSettle();
      expect(
        h.container.read(settingsProvider).decodeMode,
        DecodeMode.software,
      );
      expect(h.settingsStore.load().decodeMode, DecodeMode.software);

      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-diagnostics')),
      );
      await tester.pumpAndSettle();
      expect(find.text('libmpv (Software)'), findsOneWidget);

      await h.show(tester, const SizedBox.shrink());
    },
  );

  testWidgets(
    'settings_player_backend_and_decode_mode_hidden_on_ios',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final h = TestHarness();
      await h.pump(tester, const SettingsScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-playback')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('settings-player-backend-exo')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('settings-decode-mode-auto')),
        findsNothing,
      );

      await h.show(tester, const SizedBox.shrink());
    },
  );
}
