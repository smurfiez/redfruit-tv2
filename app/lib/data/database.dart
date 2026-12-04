// SPDX-License-Identifier: GPL-3.0-only
// Drift SQLite schema for favourites, history, search history and KV cache.

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

part 'database.g.dart';

/// Locally favourited series (offline-first, never overwritten by the cloud).
class LocalFavorites extends Table {
  TextColumn get seriesId => text()();
  TextColumn get title => text()();
  TextColumn get coverUrl => text()();
  TextColumn get badge => text().withDefault(const Constant(''))();
  IntColumn get episodeCount => integer().withDefault(const Constant(0))();
  IntColumn get addedAtMs => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{seriesId};
}

/// Resume points, one row per series.
class LocalHistory extends Table {
  TextColumn get seriesId => text()();
  TextColumn get title => text()();
  TextColumn get coverUrl => text()();
  TextColumn get episodeId => text()();
  IntColumn get episodeIndex => integer()();
  IntColumn get positionMs => integer()();
  IntColumn get durationMs => integer()();
  IntColumn get totalEpisodes => integer().withDefault(const Constant(0))();
  IntColumn get updatedAtMs => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{seriesId};
}

/// Recently submitted queries, pruned to the 20 newest rows.
class SearchHistory extends Table {
  TextColumn get query => text()();
  IntColumn get updatedAtMs => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{query};
}

/// Small JSON key/value store (device identity, cached diagnostics, ...).
class KvCache extends Table {
  TextColumn get key => text()();
  TextColumn get valueJson => text()();
  IntColumn get updatedAtMs => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{key};
}

/// Collapses a history title into the key used to recognise one drama.
///
/// The vendor exposes one drama under several ids, so the title (trimmed,
/// lowercased, whitespace runs squeezed to one space) is the primary identity.
String normalizeHistoryTitle(String title) =>
    title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Whether two history rows describe the same drama.
///
/// Both titles must be non-empty and equal once normalised; when both covers
/// are non-empty they must match as well, while a single blank cover is
/// tolerated. Seasons therefore stay apart and blank rows never merge.
bool sameHistoryDrama({
  required String titleA,
  required String coverA,
  required String titleB,
  required String coverB,
}) {
  final String normalizedA = normalizeHistoryTitle(titleA);
  final String normalizedB = normalizeHistoryTitle(titleB);
  if (normalizedA.isEmpty || normalizedA != normalizedB) return false;
  final String trimmedCoverA = coverA.trim();
  final String trimmedCoverB = coverB.trim();
  if (trimmedCoverA.isEmpty || trimmedCoverB.isEmpty) return true;
  return trimmedCoverA == trimmedCoverB;
}

@DriftDatabase(
  tables: <Type>[LocalFavorites, LocalHistory, SearchHistory, KvCache],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  /// In-memory database for widget and unit tests.
  AppDatabase.memory() : super(NativeDatabase.memory());

  @override
  int get schemaVersion => 1;

  static const int searchHistoryLimit = 20;

  int _lastTimestamp = 0;

  /// Strictly increasing wall-clock stamp: two writes in the same millisecond
  /// must still order predictably (search history and history rails depend on it).
  int _nextTimestamp() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final next = now > _lastTimestamp ? now : _lastTimestamp + 1;
    _lastTimestamp = next;
    return next;
  }

  Future<List<LocalFavorite>> favorites() =>
      (select(localFavorites)..orderBy(<OrderClauseGenerator<$LocalFavoritesTable>>[
          (t) => OrderingTerm.desc(t.addedAtMs),
        ]))
          .get();

  Future<void> addFavorite({
    required String seriesId,
    required String title,
    required String coverUrl,
    String badge = '',
    int episodeCount = 0,
    int? addedAtMs,
  }) {
    return into(localFavorites).insertOnConflictUpdate(
      LocalFavoritesCompanion.insert(
        seriesId: seriesId,
        title: title,
        coverUrl: coverUrl,
        badge: Value<String>(badge),
        episodeCount: Value<int>(episodeCount),
        addedAtMs: addedAtMs ?? _nextTimestamp(),
      ),
    );
  }

  Future<void> removeFavorite(String seriesId) =>
      (delete(localFavorites)..where((t) => t.seriesId.equals(seriesId))).go();

  Future<List<LocalHistoryData>> history() async {
    final List<LocalHistoryData> rows = await (select(localHistory)
          ..orderBy(<OrderClauseGenerator<$LocalHistoryTable>>[
            (t) => OrderingTerm.desc(t.updatedAtMs),
          ]))
        .get();
    final List<LocalHistoryData> kept = <LocalHistoryData>[];
    for (final LocalHistoryData row in rows) {
      final bool duplicate = kept.any(
        (LocalHistoryData other) => sameHistoryDrama(
          titleA: other.title,
          coverA: other.coverUrl,
          titleB: row.title,
          coverB: row.coverUrl,
        ),
      );
      if (!duplicate) kept.add(row);
    }
    return kept;
  }

  Future<void> saveHistory({
    required String seriesId,
    required String title,
    required String coverUrl,
    required String episodeId,
    required int episodeIndex,
    required int positionMs,
    required int durationMs,
    int totalEpisodes = 0,
    int? updatedAtMs,
  }) async {
    // Same drama, other id: drop the stale row before upserting the new one.
    // There is no unique index on the title, so select-then-delete is the only
    // portable way to prune.
    final List<LocalHistoryData> rows = await select(localHistory).get();
    for (final LocalHistoryData row in rows) {
      if (row.seriesId == seriesId) continue;
      final bool same = sameHistoryDrama(
        titleA: row.title,
        coverA: row.coverUrl,
        titleB: title,
        coverB: coverUrl,
      );
      if (!same) continue;
      await (delete(localHistory)..where((t) => t.seriesId.equals(row.seriesId)))
          .go();
    }
    await into(localHistory).insertOnConflictUpdate(
      LocalHistoryCompanion.insert(
        seriesId: seriesId,
        title: title,
        coverUrl: coverUrl,
        episodeId: episodeId,
        episodeIndex: episodeIndex,
        positionMs: positionMs,
        durationMs: durationMs,
        totalEpisodes: Value<int>(totalEpisodes),
        updatedAtMs: updatedAtMs ?? _nextTimestamp(),
      ),
    );
  }

  Future<void> clearHistory(String seriesId) =>
      (delete(localHistory)..where((t) => t.seriesId.equals(seriesId))).go();

  Future<List<String>> recentSearches() async {
    final rows = await (select(searchHistory)
          ..orderBy(<OrderClauseGenerator<$SearchHistoryTable>>[
            (t) => OrderingTerm.desc(t.updatedAtMs),
          ])
          ..limit(searchHistoryLimit))
        .get();
    return rows.map((row) => row.query).toList(growable: false);
  }

  Future<void> recordSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    await into(searchHistory).insertOnConflictUpdate(
      SearchHistoryCompanion.insert(
        query: trimmed,
        updatedAtMs: _nextTimestamp(),
      ),
    );
    final stale = await (select(searchHistory)
          ..orderBy(<OrderClauseGenerator<$SearchHistoryTable>>[
            (t) => OrderingTerm.desc(t.updatedAtMs),
          ])
          ..limit(-1, offset: searchHistoryLimit))
        .get();
    for (final row in stale) {
      await (delete(searchHistory)..where((t) => t.query.equals(row.query))).go();
    }
  }

  Future<void> clearSearchHistory() => delete(searchHistory).go();

  Future<String?> readKv(String key) async {
    final row = await (select(kvCache)..where((t) => t.key.equals(key)))
        .getSingleOrNull();
    return row?.valueJson;
  }

  Future<void> writeKv(String key, String valueJson) {
    return into(kvCache).insertOnConflictUpdate(
      KvCacheCompanion.insert(
        key: key,
        valueJson: valueJson,
        updatedAtMs: _nextTimestamp(),
      ),
    );
  }

  Future<void> deleteKv(String key) =>
      (delete(kvCache)..where((t) => t.key.equals(key))).go();
}
