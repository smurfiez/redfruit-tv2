// SPDX-License-Identifier: GPL-3.0-only
// Detail state: series metadata, resume point, favourite, reservation and related works.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/favorite_revision.dart';
import '../../core/session.dart';
import '../../data/database.dart';
import '../../di.dart';

/// Where playback should continue for one series.
@immutable
class ResumePoint {
  const ResumePoint({
    required this.episodeId,
    required this.episodeNumber,
    required this.positionMs,
  });

  final String episodeId;

  /// 1-based episode number, resolved against the detail's episode list.
  final int episodeNumber;

  /// Saved playhead in milliseconds.
  final int positionMs;
}

/// Immutable snapshot the detail screen renders.
@immutable
class DetailSnapshot {
  const DetailSnapshot({
    this.loading = true,
    this.detail,
    this.error,
    this.resume,
    this.favorite = false,
    this.reserved = false,
    this.relatedWorks = const <RelatedWorkDto>[],
    this.relatedFailed = false,
    this.synopsisExpanded = false,
  });

  final bool loading;
  final SeriesDetailDto? detail;
  final String? error;
  final ResumePoint? resume;
  final bool favorite;
  final bool reserved;
  final List<RelatedWorkDto> relatedWorks;

  /// `true` when the last `relatedWorks` request failed.
  final bool relatedFailed;
  final bool synopsisExpanded;

  List<EpisodeRefDto> get episodes =>
      detail?.episodes ?? const <EpisodeRefDto>[];

  int get relatedCount => relatedWorks.length;

  DetailSnapshot copyWith({
    bool? loading,
    SeriesDetailDto? detail,
    String? error,
    bool clearError = false,
    ResumePoint? resume,
    bool? favorite,
    bool? reserved,
    List<RelatedWorkDto>? relatedWorks,
    bool? relatedFailed,
    bool? synopsisExpanded,
  }) {
    return DetailSnapshot(
      loading: loading ?? this.loading,
      detail: detail ?? this.detail,
      error: clearError ? null : (error ?? this.error),
      resume: resume ?? this.resume,
      favorite: favorite ?? this.favorite,
      reserved: reserved ?? this.reserved,
      relatedWorks: relatedWorks ?? this.relatedWorks,
      relatedFailed: relatedFailed ?? this.relatedFailed,
      synopsisExpanded: synopsisExpanded ?? this.synopsisExpanded,
    );
  }
}

/// Loads and mutates everything the detail screen shows.
///
/// Resume points come from Drift and, when signed in, the cloud; the newer of
/// the two wins. Favourites are written locally always and mirrored to the
/// cloud when a session exists, so signing out never loses local rows.
class DetailController extends StateNotifier<DetailSnapshot> {
  DetailController({
    required this.seriesId,
    required this.bridge,
    required this.database,
    required this.session,
    this.onFavoriteChanged,
  }) : super(const DetailSnapshot());

  final String seriesId;
  final Bridge bridge;
  final AppDatabase database;
  final SessionController session;

  /// Called after this screen persists a favourite toggle so other screens can
  /// re-read it (see `favoriteRevisionProvider`).
  final VoidCallback? onFavoriteChanged;

  int _generation = 0;

  /// Loads the detail, resume point, favourite state and related works.
  Future<void> load() async {
    final generation = ++_generation;
    state = state.copyWith(loading: true, clearError: true);
    try {
      await session.restore();
      final credentials = session.state.credentialsJson;
      final detail = await bridge.seriesDetail(seriesId: seriesId);
      final localHistory = await database.history();
      final localFavorites = await database.favorites();
      final List<CloudProgressDto> cloudHistory = credentials == null
          ? const <CloudProgressDto>[]
          : await _guarded(
              () => bridge.cloudHistory(credentialsJson: credentials),
              const <CloudProgressDto>[],
            );
      final List<SeriesCardDto> cloudFavorites = credentials == null
          ? const <SeriesCardDto>[]
          : await _guarded(
              () => bridge.cloudFavorites(credentialsJson: credentials),
              const <SeriesCardDto>[],
            );
      final List<SeriesCardDto> cloudReservations =
          credentials == null || !detail.upcoming
              ? const <SeriesCardDto>[]
              : await _guarded(
                  () => bridge.cloudReservations(
                    credentialsJson: credentials,
                    online: !detail.upcoming,
                  ),
                  const <SeriesCardDto>[],
                );
      if (!mounted || generation != _generation) return;

      state = DetailSnapshot(
        loading: false,
        detail: detail,
        resume: _resumeFor(detail, localHistory, cloudHistory),
        favorite: localFavorites.any((row) => row.seriesId == seriesId) ||
            cloudFavorites.any((card) => card.id == seriesId),
        reserved: cloudReservations.any((card) => card.id == seriesId),
        synopsisExpanded: state.synopsisExpanded,
      );
      unawaited(_loadRelated(generation));
    } catch (error) {
      if (!mounted || generation != _generation) return;
      state = state.copyWith(loading: false, error: '$error');
    }
  }

  /// Retries the whole screen after a failure.
  Future<void> reload() => load();

  /// Expands or collapses the three-line synopsis.
  void toggleSynopsis() {
    state = state.copyWith(synopsisExpanded: !state.synopsisExpanded);
  }

  /// Adds/removes the favourite locally and, when signed in, in the cloud.
  Future<void> toggleFavorite() async {
    final detail = state.detail;
    if (detail == null) return;
    final next = !state.favorite;
    state = state.copyWith(favorite: next);
    final credentials = session.state.credentialsJson;
    try {
      if (credentials != null) {
        await bridge.setCloudFavorite(
          credentialsJson: credentials,
          seriesId: seriesId,
          add: next,
        );
      }
      if (next) {
        await database.addFavorite(
          seriesId: seriesId,
          title: detail.title,
          coverUrl: detail.coverUrl,
          episodeCount: detail.totalEpisodes,
        );
      } else {
        await database.removeFavorite(seriesId);
      }
      onFavoriteChanged?.call();
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(favorite: !next);
    }
  }

  /// Re-reads only the local favourite row, for a toggle made elsewhere (the
  /// player HUD). No network and no full [load].
  Future<void> refreshFavorite() async {
    if (!mounted || state.detail == null || state.loading) return;
    final bool favorite;
    try {
      final rows = await database.favorites();
      favorite = rows.any((LocalFavorite row) => row.seriesId == seriesId);
    } catch (_) {
      return;
    }
    if (!mounted || state.detail == null || state.favorite == favorite) return;
    state = state.copyWith(favorite: favorite);
  }

  /// Reserves an upcoming series; the screen sends signed-out users to /account.
  Future<void> reserve() async {
    final credentials = session.state.credentialsJson;
    if (credentials == null || state.reserved) return;
    try {
      await bridge.reserveUpcoming(
        credentialsJson: credentials,
        seriesId: seriesId,
      );
    } catch (_) {
      return;
    }
    if (!mounted) return;
    state = state.copyWith(reserved: true);
  }

  Future<void> _loadRelated(int generation) async {
    try {
      final works = await bridge.relatedWorks(seriesId: seriesId);
      if (!mounted || generation != _generation) return;
      final sorted = List<RelatedWorkDto>.of(works)
        ..sort((a, b) {
          final left = a.seasonNumber ?? (1 << 30);
          final right = b.seasonNumber ?? (1 << 30);
          return left.compareTo(right);
        });
      state = state.copyWith(relatedWorks: sorted, relatedFailed: false);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      state = state.copyWith(relatedFailed: true);
    }
  }

  ResumePoint? _resumeFor(
    SeriesDetailDto detail,
    List<LocalHistoryData> localRows,
    List<CloudProgressDto> cloudRows,
  ) {
    LocalHistoryData? local;
    for (final row in localRows) {
      if (row.seriesId == seriesId) {
        local = row;
        break;
      }
    }
    CloudProgressDto? cloud;
    for (final row in cloudRows) {
      if (row.seriesId == seriesId) {
        cloud = row;
        break;
      }
    }
    if (local == null && cloud == null) return null;

    final localWins =
        local != null && (cloud == null || local.updatedAtMs >= cloud.readTimestampMs);
    if (localWins) {
      return ResumePoint(
        episodeId: local.episodeId,
        episodeNumber: _episodeNumber(detail, local.episodeId, local.episodeIndex),
        positionMs: local.positionMs,
      );
    }
    final cloudRow = cloud!;
    return ResumePoint(
      episodeId: cloudRow.episodeId,
      episodeNumber:
          _episodeNumber(detail, cloudRow.episodeId, cloudRow.vidIndex),
      positionMs: cloudRow.currentPlayMs,
    );
  }

  int _episodeNumber(SeriesDetailDto detail, String episodeId, int fallback) {
    for (final episode in detail.episodes) {
      if (episode.id == episodeId) return episode.number;
    }
    return fallback < 1 ? 1 : fallback;
  }

  /// Cloud lookups are best effort: a failure must never blank the detail page.
  Future<T> _guarded<T>(Future<T> Function() request, T fallback) async {
    try {
      return await request();
    } catch (_) {
      return fallback;
    }
  }
}

/// One controller per series id, disposed when the screen leaves the tree.
final detailControllerProvider = StateNotifierProvider.autoDispose
    .family<DetailController, DetailSnapshot, String>((ref, seriesId) {
  return DetailController(
    seriesId: seriesId,
    bridge: ref.watch(bridgeProvider),
    database: ref.watch(databaseProvider),
    session: ref.watch(sessionProvider.notifier),
    onFavoriteChanged: () =>
        ref.read(favoriteRevisionProvider.notifier).state++,
  );
});
