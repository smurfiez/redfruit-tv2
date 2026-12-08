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

/// Whitespace runs inside a history title; compiled once because Dart does not
/// cache `RegExp` construction and the dedup loops call this per row.
final RegExp _whitespaceRun = RegExp(r'\s+');

/// Collapses a history title into the key used to recognise one drama.
///
/// The vendor exposes one drama under several ids, so the title (trimmed,
/// lowercased, whitespace runs squeezed to one space) is the primary identity.
String normalizeHistoryTitle(String title) =>
    title.trim().toLowerCase().replaceAll(_whitespaceRun, ' ');

/// A history row's drama identity, normalised once for repeated comparisons.
///
/// [sameHistoryDrama] normalises both titles on every call, so dedup loops that
/// compare one row against every kept row are O(n²) in regex work. Build one
/// key per row instead and compare keys.
class DramaMatchKey {
  DramaMatchKey(String title, String cover)
    : title = normalizeHistoryTitle(title),
      cover = cover.trim();

  /// Normalised title; equal titles of non-empty rows describe one drama.
  final String title;

  /// Trimmed cover url; a blank cover on either side is tolerated.
  final String cover;

  /// Whether this key and [other] describe the same drama.
  ///
  /// Both titles must be non-empty and equal; when both covers are non-empty
  /// they must match as well, while a single blank cover is tolerated. Seasons
  /// therefore stay apart and blank rows never merge.
  bool matches(DramaMatchKey other) {
    if (title.isEmpty || title != other.title) return false;
    if (cover.isEmpty || other.cover.isEmpty) return true;
    return cover == other.cover;
  }
}

/// Whether two history rows describe the same drama.
///
/// See [DramaMatchKey.matches] for the rule.
bool sameHistoryDrama({
  required String titleA,
  required String coverA,
  required String titleB,
  required String coverB,
}) => DramaMatchKey(titleA, coverA).matches(DramaMatchKey(titleB, coverB));

@DriftDatabase(
  tables: <Type>[LocalFavorites, LocalHistory, SearchHistory, KvCache],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  /// In-memory database for widget and unit tests.
  AppDatabase.memory() : super(NativeDatabase.memory());

  @override
  int get schemaVersion => 2;

  /// Indexes for the three `ORDER BY ..._at_ms` reads (`history`, `favorites`
  /// and `recentSearches`/`recordSearch`), which are full scans without them.
  ///
  /// Raw statements rather than `@TableIndex` so the same DDL serves a fresh
  /// create and the v1 -> v2 upgrade, with no generated-code change.
  static const List<String> _indexStatements = <String>[
    'CREATE INDEX IF NOT EXISTS idx_local_history_updated_at '
        'ON local_history (updated_at_ms)',
    'CREATE INDEX IF NOT EXISTS idx_local_favorites_added_at '
        'ON local_favorites (added_at_ms)',
    'CREATE INDEX IF NOT EXISTS idx_search_history_updated_at '
        'ON search_history (updated_at_ms)',
  ];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
      await _createIndexes();
    },
    // v1 shipped without secondary indexes; create them in place, which leaves
    // every existing row untouched. IF NOT EXISTS keeps a partly-migrated
    // database safe to reopen.
    onUpgrade: (Migrator m, int from, int to) => _createIndexes(),
  );

  Future<void> _createIndexes() async {
    for (final String statement in _indexStatements) {
      await customStatement(statement);
    }
  }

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
    // Precompute each row's match key once; comparing rows directly would
    // re-normalise both titles on every one of the O(n²) comparisons.
    final List<LocalHistoryData> kept = <LocalHistoryData>[];
    final List<DramaMatchKey> keptKeys = <DramaMatchKey>[];
    for (final LocalHistoryData row in rows) {
      final DramaMatchKey key = DramaMatchKey(row.title, row.coverUrl);
      if (keptKeys.any(key.matches)) continue;
      kept.add(row);
      keptKeys.add(key);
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
  }) {
    // One transaction: the prune and the upsert must land together instead of
    // paying a separate implicit transaction (and fsync) per statement.
    return transaction(() async {
      // Same drama, other id: drop the stale rows before upserting the new one.
      // There is no unique index on the title, so select-then-delete is the
      // only portable way to prune; the deletes are batched into one statement.
      final List<LocalHistoryData> rows = await select(localHistory).get();
      final DramaMatchKey key = DramaMatchKey(title, coverUrl);
      final List<String> staleIds = <String>[
        for (final LocalHistoryData row in rows)
          if (row.seriesId != seriesId &&
              DramaMatchKey(row.title, row.coverUrl).matches(key))
            row.seriesId,
      ];
      if (staleIds.isNotEmpty) {
        await (delete(localHistory)..where((t) => t.seriesId.isIn(staleIds)))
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
    });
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
    await transaction(() async {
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
      if (stale.isEmpty) return;
      await (delete(searchHistory)
            ..where((t) => t.query.isIn(stale.map((row) => row.query))))
          .go();
    });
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
