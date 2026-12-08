// SPDX-License-Identifier: GPL-3.0-only
// Drift CRUD, settings round-trip and Android 7 Keystore recovery.

import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/design/liquid_glass.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';

/// A keystore whose entries cannot be decrypted (Android 7 corruption).
class _CorruptKeystore extends FlutterSecureStorage {
  _CorruptKeystore() : super(aOptions: const AndroidOptions(resetOnError: false));

  int deletes = 0;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(
      code: 'BadPaddingException',
      message: 'AEADBadTagException',
    );
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    deletes += 1;
  }
}

void main() {
  group('AppDatabase', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.memory());
    tearDown(() => db.close());

    test('favourites round-trip newest-first', () async {
      await db.addFavorite(
        seriesId: 's1',
        title: 'One',
        coverUrl: 'https://example.test/1.jpg',
        badge: 'Hot',
        episodeCount: 12,
        addedAtMs: 1000,
      );
      await db.addFavorite(
        seriesId: 's2',
        title: 'Two',
        coverUrl: 'https://example.test/2.jpg',
        addedAtMs: 2000,
      );

      final rows = await db.favorites();
      expect(rows.map((r) => r.seriesId), <String>['s2', 's1']);
      expect(rows.last.badge, 'Hot');
      expect(rows.last.episodeCount, 12);

      await db.removeFavorite('s2');
      expect((await db.favorites()).single.seriesId, 's1');
    });

    test('history upserts one row per series', () async {
      await db.saveHistory(
        seriesId: 's1',
        title: 'One',
        coverUrl: 'c',
        episodeId: 'e1',
        episodeIndex: 0,
        positionMs: 5000,
        durationMs: 60000,
        totalEpisodes: 12,
        updatedAtMs: 1000,
      );
      await db.saveHistory(
        seriesId: 's1',
        title: 'One',
        coverUrl: 'c',
        episodeId: 'e2',
        episodeIndex: 1,
        positionMs: 1000,
        durationMs: 60000,
        totalEpisodes: 12,
        updatedAtMs: 2000,
      );

      final rows = await db.history();
      expect(rows, hasLength(1));
      expect(rows.single.episodeId, 'e2');
      expect(rows.single.positionMs, 1000);

      await db.clearHistory('s1');
      expect(await db.history(), isEmpty);
    });

    test('save_history_prunes_the_same_drama_under_another_id', () async {
      await db.saveHistory(
        seriesId: 'dead',
        title: 'Drama',
        coverUrl: 'https://cdn/c.jpg',
        episodeId: 'dead-e1',
        episodeIndex: 3,
        positionMs: 5000,
        durationMs: 60000,
        updatedAtMs: 1000,
      );
      await db.saveHistory(
        seriesId: 'canonical',
        title: 'Drama',
        coverUrl: 'https://cdn/c.jpg',
        episodeId: 'canonical-e1',
        episodeIndex: 4,
        positionMs: 6000,
        durationMs: 60000,
        updatedAtMs: 2000,
      );

      // The old id is pruned from the table, not merely hidden on read.
      final rows = await db.select(db.localHistory).get();
      expect(rows.map((r) => r.seriesId), <String>['canonical']);
      final visible = await db.history();
      expect(visible.map((r) => r.seriesId), <String>['canonical']);
      expect(visible.single.episodeId, 'canonical-e1');
    });

    test('save_history_keeps_distinct_seasons', () async {
      await db.saveHistory(
        seriesId: 'season-1',
        title: 'Drama 第一季',
        coverUrl: 'https://cdn/c.jpg',
        episodeId: 'season-1-e1',
        episodeIndex: 0,
        positionMs: 1000,
        durationMs: 60000,
        updatedAtMs: 1000,
      );
      await db.saveHistory(
        seriesId: 'season-2',
        title: 'Drama 第二季',
        coverUrl: 'https://cdn/c.jpg',
        episodeId: 'season-2-e1',
        episodeIndex: 0,
        positionMs: 2000,
        durationMs: 60000,
        updatedAtMs: 2000,
      );

      expect(await db.history(), hasLength(2));
    });

    test('history_collapses_legacy_duplicates_on_read', () async {
      // Rows written before the prune existed must collapse without a rewrite.
      await db.into(db.localHistory).insert(
        LocalHistoryCompanion.insert(
          seriesId: 'legacy-old',
          title: 'Drama',
          coverUrl: 'https://cdn/c.jpg',
          episodeId: 'legacy-old-e1',
          episodeIndex: 0,
          positionMs: 1000,
          durationMs: 60000,
          updatedAtMs: 1000,
        ),
      );
      await db.into(db.localHistory).insert(
        LocalHistoryCompanion.insert(
          seriesId: 'legacy-new',
          title: 'Drama',
          coverUrl: 'https://cdn/c.jpg',
          episodeId: 'legacy-new-e1',
          episodeIndex: 1,
          positionMs: 2000,
          durationMs: 60000,
          updatedAtMs: 2000,
        ),
      );

      final rows = await db.history();
      expect(rows, hasLength(1));
      expect(rows.single.seriesId, 'legacy-new');
      expect(rows.single.updatedAtMs, 2000);
    });

    test('history_never_collapses_rows_without_a_title_or_cover', () async {
      await db.into(db.localHistory).insert(
        LocalHistoryCompanion.insert(
          seriesId: 'blank-a',
          title: '',
          coverUrl: '',
          episodeId: 'blank-a-e1',
          episodeIndex: 0,
          positionMs: 1000,
          durationMs: 60000,
          updatedAtMs: 1000,
        ),
      );
      await db.into(db.localHistory).insert(
        LocalHistoryCompanion.insert(
          seriesId: 'blank-b',
          title: '',
          coverUrl: '',
          episodeId: 'blank-b-e1',
          episodeIndex: 0,
          positionMs: 2000,
          durationMs: 60000,
          updatedAtMs: 2000,
        ),
      );

      expect(await db.history(), hasLength(2));
    });

    test('history_match_key_normalises_titles_and_respects_covers', () {
      expect(normalizeHistoryTitle('  Drama \t 第一季 \n'), 'drama 第一季');
      expect(normalizeHistoryTitle('DRAMA'), normalizeHistoryTitle('drama'));

      expect(
        sameHistoryDrama(
          titleA: 'Drama',
          coverA: 'https://cdn/c.jpg',
          titleB: '  drama ',
          coverB: 'https://cdn/c.jpg ',
        ),
        isTrue,
      );
      // A blank cover on one side is tolerated, two different covers are not.
      expect(
        sameHistoryDrama(
          titleA: 'Drama',
          coverA: '',
          titleB: 'Drama',
          coverB: 'https://cdn/c.jpg',
        ),
        isTrue,
      );
      expect(
        sameHistoryDrama(
          titleA: 'Drama',
          coverA: 'https://cdn/a.jpg',
          titleB: 'Drama',
          coverB: 'https://cdn/b.jpg',
        ),
        isFalse,
      );
      // Seasons and blank titles never merge.
      expect(
        sameHistoryDrama(
          titleA: 'Drama 第一季',
          coverA: 'https://cdn/c.jpg',
          titleB: 'Drama 第二季',
          coverB: 'https://cdn/c.jpg',
        ),
        isFalse,
      );
      expect(
        sameHistoryDrama(
          titleA: '',
          coverA: '',
          titleB: '',
          coverB: '',
        ),
        isFalse,
      );
    });

    test('search history keeps the newest 20 entries', () async {
      for (var i = 0; i < 25; i++) {
        await db.recordSearch('query-$i');
      }
      final rows = await db.recentSearches();
      expect(rows, hasLength(20));
      expect(rows.first, 'query-24');
      expect(rows.contains('query-0'), isFalse);

      await db.recordSearch('  query-24  ');
      expect((await db.recentSearches()).first, 'query-24');
    });

    test('kv cache stores and deletes JSON', () async {
      await db.writeKv('identity', '{"device_id":"1"}');
      expect(await db.readKv('identity'), '{"device_id":"1"}');
      await db.deleteKv('identity');
      expect(await db.readKv('identity'), isNull);
    });
  });

  group('AppDatabase migration', () {
    test('v1_to_v2_upgrade_adds_indexes_and_keeps_rows', () async {
      // Two handles open the same file in sequence (v1, then upgraded); drift
      // warns about that pattern even when the first one is closed.
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      addTearDown(
        () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false,
      );
      const List<String> indexNames = <String>[
        'idx_local_history_updated_at',
        'idx_local_favorites_added_at',
        'idx_search_history_updated_at',
      ];
      final Directory dir = await Directory.systemTemp.createTemp('rf_db_');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File(p.join(dir.path, 'redfruit.sqlite'));

      // Model a shipped v1 install: drift creates the current schema, then the
      // indexes are dropped and the user_version rolled back to 1.
      final AppDatabase v1 = AppDatabase(NativeDatabase(file));
      await v1.saveHistory(
        seriesId: 's1',
        title: 'Drama',
        coverUrl: 'https://cdn/c.jpg',
        episodeId: 'e7',
        episodeIndex: 6,
        positionMs: 42000,
        durationMs: 600000,
        updatedAtMs: 2000,
      );
      await v1.addFavorite(
        seriesId: 's1',
        title: 'Drama',
        coverUrl: 'https://cdn/c.jpg',
        addedAtMs: 1000,
      );
      await v1.recordSearch('  drama  ');
      for (final String name in indexNames) {
        await v1.customStatement('DROP INDEX $name');
      }
      await v1.customStatement('PRAGMA user_version = 1');
      await v1.close();

      // Opening the v1 file runs onUpgrade to schemaVersion 2.
      final AppDatabase upgraded = AppDatabase(NativeDatabase(file));
      addTearDown(upgraded.close);

      final List<String> historyPlan = <String>[
        for (final row in await upgraded
            .customSelect("PRAGMA index_list('local_history')")
            .get())
          row.read<String>('name'),
      ];
      final List<String> favoritePlan = <String>[
        for (final row in await upgraded
            .customSelect("PRAGMA index_list('local_favorites')")
            .get())
          row.read<String>('name'),
      ];
      final List<String> searchPlan = <String>[
        for (final row in await upgraded
            .customSelect("PRAGMA index_list('search_history')")
            .get())
          row.read<String>('name'),
      ];
      expect(historyPlan, contains('idx_local_history_updated_at'));
      expect(favoritePlan, contains('idx_local_favorites_added_at'));
      expect(searchPlan, contains('idx_search_history_updated_at'));
      expect(
        (await upgraded.customSelect('PRAGMA user_version').getSingle())
            .read<int>('user_version'),
        2,
      );

      // Existing rows survive the upgrade untouched.
      final List<LocalHistoryData> history = await upgraded.history();
      expect(history, hasLength(1));
      expect(history.single.seriesId, 's1');
      expect(history.single.episodeId, 'e7');
      expect(history.single.positionMs, 42000);
      expect(history.single.updatedAtMs, 2000);
      final List<LocalFavorite> favorites = await upgraded.favorites();
      expect(favorites.single.seriesId, 's1');
      expect(favorites.single.addedAtMs, 1000);
      expect(await upgraded.recentSearches(), <String>['drama']);
    });
  });

  group('SettingsStore', () {
    test('defaults match the plan', () {
      final settings = SettingsStore(MapSettingsPersistence()).load();
      expect(settings.themePreset, AppThemePreset.midnight);
      expect(settings.glassFidelity, GlassFidelity.liquidGlass);
      expect(settings.localeOverride, isNull);
      expect(settings.defaultQuality, 1080);
      expect(settings.autoDowngradeQuality, isTrue);
      expect(settings.homeAutoPlay, isTrue);
      expect(settings.autoNextEpisode, isTrue);
      expect(settings.crossSeasonAutoPlay, isFalse);
      expect(settings.defaultSpeed, 1.0);
      expect(settings.rotationDegrees, 0);
      expect(settings.aspectMode, AspectMode.fit);
      expect(settings.persistentProgressStrip, isFalse);
      expect(settings.danmakuEnabled, isTrue);
      expect(settings.danmakuOpacity, 0.8);
      expect(settings.danmakuFontScale, 1.0);
      expect(settings.danmakuMaxLanes, 4);
      expect(settings.searchUseSystemIme, isFalse);
    });

    test('save/load round-trips every field', () async {
      final store = SettingsStore(MapSettingsPersistence());
      final saved = const AppSettings().copyWith(
        themePreset: AppThemePreset.forest,
        glassFidelity: GlassFidelity.frostedLite,
        localeOverride: 'zh',
        defaultQuality: 720,
        autoDowngradeQuality: false,
        homeAutoPlay: false,
        autoNextEpisode: false,
        crossSeasonAutoPlay: true,
        defaultSpeed: 1.25,
        rotationDegrees: 90,
        aspectMode: AspectMode.zoom,
        persistentProgressStrip: true,
        danmakuEnabled: false,
        danmakuOpacity: 0.4,
        danmakuFontScale: 1.3,
        danmakuMaxLanes: 6,
        searchUseSystemIme: true,
      );
      await store.save(saved);
      expect(store.load(), saved);
    });

    test('illegal stored values fall back to defaults', () {
      final store = SettingsStore(
        MapSettingsPersistence(<String, Object>{
          SettingsPersistence.themeKey: 'neon',
          SettingsPersistence.qualityKey: 4320,
          SettingsPersistence.speedKey: 9.0,
          SettingsPersistence.localeKey: 'fr',
          SettingsPersistence.danmakuLanesKey: 12,
        }),
      );
      final settings = store.load();
      expect(settings.themePreset, AppThemePreset.midnight);
      expect(settings.defaultQuality, 1080);
      expect(settings.defaultSpeed, 1.0);
      expect(settings.localeOverride, isNull);
      expect(settings.danmakuMaxLanes, 4);
    });

    test('API <= 28 defaults glassFidelity to frostedLite while preserving overrides', () {
      expect(defaultGlassFidelityForApiLevel(24), GlassFidelity.frostedLite);
      expect(defaultGlassFidelityForApiLevel(28), GlassFidelity.frostedLite);
      expect(defaultGlassFidelityForApiLevel(29), GlassFidelity.liquidGlass);
      // Unknown API level fails safe instead of enabling the blur tier.
      expect(defaultGlassFidelityForApiLevel(0), GlassFidelity.frostedLite);
      // A 32-bit ABI cannot run the blur shader even on a new API level.
      expect(
        defaultGlassFidelityForApiLevel(31, abi: 'armeabi-v7a'),
        GlassFidelity.frostedLite,
      );
      expect(
        defaultGlassFidelityForApiLevel(31, abi: 'arm64-v8a'),
        GlassFidelity.liquidGlass,
      );

      final defaultApi28 = SettingsStore(
        MapSettingsPersistence(),
        defaultGlassFidelity: defaultGlassFidelityForApiLevel(28),
      );
      expect(defaultApi28.load().glassFidelity, GlassFidelity.frostedLite);

      final overridden = SettingsStore(
        MapSettingsPersistence(<String, Object>{
          SettingsPersistence.glassKey: GlassFidelity.liquidGlass.name,
        }),
        defaultGlassFidelity: defaultGlassFidelityForApiLevel(28),
      );
      expect(overridden.load().glassFidelity, GlassFidelity.liquidGlass);
    });
  });

  group('AndroidSecureStore', () {
    test('a corrupt Keystore entry clears the key and returns null', () async {
      final keystore = _CorruptKeystore();
      final store = AndroidSecureStore(storage: keystore);

      expect(await store.readCredentials(), isNull);
      expect(keystore.deletes, 1);
    });

    test('the in-memory store round-trips without throwing', () async {
      final store = InMemorySecureStore();
      expect(await store.readCredentials(), isNull);
      await store.writeCredentials('{"cookie":"x"}');
      expect(await store.readCredentials(), '{"cookie":"x"}');
      await store.clearCredentials();
      expect(await store.readCredentials(), isNull);
    });
  });
}
