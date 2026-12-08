// SPDX-License-Identifier: GPL-3.0-only
// Library data: Drift favourites/history kept strictly apart from cloud rows.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/bridge.dart';
import '../../core/rf_log.dart';
import '../../data/database.dart';

/// Top-level segmented toggle.
enum LibraryScope { local, account }

/// Sub-tab inside the Local scope.
enum LibraryLocalSection { favorites, watchHistory }

/// Sub-tab inside the Account scope.
enum LibraryAccountSection { favorites, cloudHistory, reservations }

/// Loads and mutates the Local (Drift) and Account (cloud) library sources.
///
/// The two sources live in separate fields and are never merged, so signing out
/// or a failing cloud call can never blank or overwrite local records.
class LibraryController extends ChangeNotifier {
  LibraryController(this._bridge, this._database);

  final Bridge _bridge;
  final AppDatabase _database;

  LibraryScope _scope = LibraryScope.local;
  LibraryLocalSection _localSection = LibraryLocalSection.favorites;
  LibraryAccountSection _accountSection = LibraryAccountSection.favorites;
  bool _reservationsOnline = true;

  List<LocalFavorite> _localFavorites = const <LocalFavorite>[];
  List<LocalHistoryData> _localHistory = const <LocalHistoryData>[];
  bool _localLoading = true;
  bool _localFailed = false;

  String? _credentials;
  List<SeriesCardDto> _cloudFavorites = const <SeriesCardDto>[];
  List<CloudProgressDto> _cloudHistory = const <CloudProgressDto>[];
  List<SeriesCardDto> _cloudReservations = const <SeriesCardDto>[];
  bool _cloudLoading = false;
  bool _cloudFailed = false;
  /// Last cloud failure message, surfaced through RFLog for diagnostics.
  String? _cloudError;
  bool _disposed = false;

  LibraryScope get scope => _scope;
  LibraryLocalSection get localSection => _localSection;
  LibraryAccountSection get accountSection => _accountSection;

  /// `true` selects the online reservations pill, `false` the upcoming one.
  bool get reservationsOnline => _reservationsOnline;

  List<LocalFavorite> get localFavorites => _localFavorites;
  List<LocalHistoryData> get localHistory => _localHistory;
  bool get localLoading => _localLoading;
  bool get localFailed => _localFailed;

  bool get signedIn => _credentials != null;

  List<SeriesCardDto> get cloudFavorites => _cloudFavorites;
  List<CloudProgressDto> get cloudHistory => _cloudHistory;
  List<SeriesCardDto> get cloudReservations => _cloudReservations;
  bool get cloudLoading => _cloudLoading;
  bool get cloudFailed => _cloudFailed;
  /// The last cloud load failure, or `null` when everything succeeded.
  String? get cloudError => _cloudError;

  /// Loads every local row once; safe to call repeatedly.
  Future<void> loadLocal() async {
    _localLoading = true;
    _localFailed = false;
    _notify();
    try {
      final List<LocalFavorite> favorites = await _database.favorites();
      final List<LocalHistoryData> history = await _database.history();
      if (_disposed) return;
      _localFavorites = favorites;
      _localHistory = history;
    } catch (_) {
      if (_disposed) return;
      _localFailed = true;
    }
    _localLoading = false;
    _notify();
  }

  /// Attaches or drops the account credentials.
  ///
  /// Cloud rows are cleared on every credential change; local rows are never
  /// touched. Signing in (including restoring credentials at startup) switches
  /// the Library to the Account shelf, because a signed-in user's own rows are
  /// what they expect to see first. Re-attaching an unchanged or refreshed
  /// credential blob keeps whatever shelf the user has selected. Signing out
  /// always returns to Local.
  void setCredentials(String? credentials) {
    if (_credentials == credentials) return;
    final bool signingIn = _credentials == null && credentials != null;
    _credentials = credentials;
    _cloudFavorites = const <SeriesCardDto>[];
    _cloudHistory = const <CloudProgressDto>[];
    _cloudReservations = const <SeriesCardDto>[];
    _cloudFailed = false;
    _cloudLoading = false;
    _cloudError = null;
    if (credentials == null) {
      _scope = LibraryScope.local;
    } else if (signingIn) {
      _scope = LibraryScope.account;
    }
    if (credentials != null && _scope == LibraryScope.account) {
      unawaited(_loadCloud());
    }
    _notify();
  }

  Future<void> selectScope(LibraryScope scope) async {
    if (_scope == scope) return;
    _scope = scope;
    _notify();
    if (scope == LibraryScope.account) await _loadCloud();
  }

  Future<void> selectLocalSection(LibraryLocalSection section) async {
    if (_localSection == section) return;
    _localSection = section;
    _notify();
    await loadLocal();
  }

  Future<void> selectAccountSection(LibraryAccountSection section) async {
    if (_accountSection == section) return;
    _accountSection = section;
    _notify();
    await _loadCloud();
  }

  Future<void> setReservationsOnline(bool online) async {
    if (_reservationsOnline == online) return;
    _reservationsOnline = online;
    _notify();
    if (_scope == LibraryScope.account &&
        _accountSection == LibraryAccountSection.reservations) {
      await _loadCloud();
    }
  }

  /// Reloads whichever source the visible tab needs.
  Future<void> refresh() async {
    await loadLocal();
    if (_scope == LibraryScope.account) await _loadCloud();
  }

  /// Removes one local favourite; cloud rows are untouched.
  Future<void> removeLocalFavorite(String seriesId) async {
    await _database.removeFavorite(seriesId);
    await loadLocal();
  }

  /// Clears one local resume point.
  Future<void> clearLocalHistory(String seriesId) async {
    await _database.clearHistory(seriesId);
    await loadLocal();
  }

  Future<void> _loadCloud() async {
    final String? credentials = _credentials;
    if (credentials == null) {
      _cloudLoading = false;
      return;
    }
    _cloudLoading = true;
    _cloudFailed = false;
    _notify();
    try {
      if (_accountSection == LibraryAccountSection.favorites) {
        final List<SeriesCardDto> rows = await _bridge.cloudFavorites(
          credentialsJson: credentials,
        );
        if (_disposed) return;
        _cloudFavorites = rows;
      } else if (_accountSection == LibraryAccountSection.cloudHistory) {
        final List<CloudProgressDto> rows = await _bridge.cloudHistory(
          credentialsJson: credentials,
        );
        if (_disposed) return;
        _cloudHistory = _collapseCloudHistory(rows);
      } else {
        final List<SeriesCardDto> rows = await _bridge.cloudReservations(
          credentialsJson: credentials,
          online: _reservationsOnline,
        );
        if (_disposed) return;
        _cloudReservations = rows;
      }
    } catch (error) {
      if (_disposed) return;
      _cloudFailed = true;
      _cloudError = error.toString();
      RfLog.log(
        'library cloud load failed (section=$_accountSection): $error',
      );
    }
    _cloudLoading = false;
    _notify();
  }

  /// Collapses cloud rows that describe one drama under several vendor ids.
  ///
  /// Rows are grouped by [CloudProgressDto.seriesId] first, then by drama title
  /// and cover ([DramaMatchKey]); the freshest `readTimestampMs` of each group
  /// survives, at the position the group first appeared. Match keys are
  /// computed once per row so the scan does no repeated title normalisation.
  List<CloudProgressDto> _collapseCloudHistory(List<CloudProgressDto> rows) {
    final List<CloudProgressDto> kept = <CloudProgressDto>[];
    final List<DramaMatchKey> keptKeys = <DramaMatchKey>[];
    for (final CloudProgressDto row in rows) {
      final DramaMatchKey key = DramaMatchKey(row.title, row.coverUrl);
      int index = -1;
      for (int i = 0; i < kept.length; i++) {
        if (kept[i].seriesId == row.seriesId || keptKeys[i].matches(key)) {
          index = i;
          break;
        }
      }
      if (index < 0) {
        kept.add(row);
        keptKeys.add(key);
      } else if (row.readTimestampMs > kept[index].readTimestampMs) {
        kept[index] = row;
        // Keep the key in step: the winner may carry another cover url.
        keptKeys[index] = key;
      }
    }
    return kept;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
