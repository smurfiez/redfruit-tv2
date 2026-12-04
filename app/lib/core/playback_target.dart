// SPDX-License-Identifier: GPL-3.0-only
// Resolves a history row to a playable target, healing dead upstream ids.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/database.dart';
import '../di.dart';
import 'bridge.dart';
import 'session.dart';

/// Resolved playback destination: canonical series, episode and resume point.
class PlaybackTarget {
  const PlaybackTarget({
    required this.seriesId,
    required this.episodeId,
    required this.startMs,
  });

  final String seriesId;
  final String episodeId;
  final int startMs;
}

/// Player route that resumes [seriesId] at [startMs].
String playerRouteFor({
  required String seriesId,
  required String episodeId,
  required int startMs,
}) =>
    Uri(
      path: '/player/$seriesId/$episodeId',
      queryParameters: <String, String>{'startMs': '$startMs'},
    ).toString();

/// Opens [pick] on the TV: resolves its resume point, then pushes the player.
///
/// Used by the phone remote, where the phone selects a series but playback
/// belongs to the TV. The newest local/cloud history row supplies the episode
/// to resume; without one, the pick's first episode plays from the start.
/// Takes the [GoRouter] as a parameter so this file never depends on
/// `router.dart` (that would close the
/// `library_screen.dart → router.dart` import cycle).
Future<void> openSeriesOnTv({
  required WidgetRef ref,
  required GoRouter router,
  required PhoneInputPickDto pick,
}) async {
  await ref.read(sessionProvider.notifier).restore();
  final Bridge bridge = ref.read(bridgeProvider);
  final AppDatabase database = ref.read(databaseProvider);
  final String? credentialsJson = ref.read(sessionProvider).credentialsJson;
  final String resumeEpisodeId =
      await _resumeEpisodeId(
        bridge: bridge,
        database: database,
        credentialsJson: credentialsJson,
        seriesId: pick.seriesId,
        title: pick.title,
      ) ??
      pick.firstEpisodeId;
  final PlaybackTarget target = await resolvePlaybackTarget(
    bridge: bridge,
    database: database,
    credentialsJson: credentialsJson,
    seriesId: pick.seriesId,
    title: pick.title,
    episodeId: resumeEpisodeId,
  );
  if (target.episodeId.isEmpty) return;
  router.push(
    playerRouteFor(
      seriesId: target.seriesId,
      episodeId: target.episodeId,
      startMs: target.startMs,
    ),
  );
}

/// Resolves a history row to a playable (canonical id, episode, start) triple.
///
/// A player-written row may carry the upstream `series_id`, which is not a
/// valid `book_id`; the detail fetch then comes back empty. Search the stored
/// title once, confirm the candidate carries the same episode, and rewrite the
/// local row so the repair sticks.
Future<PlaybackTarget> resolvePlaybackTarget({
  required Bridge bridge,
  required AppDatabase database,
  required String? credentialsJson,
  required String seriesId,
  required String title,
  required String episodeId,
}) async {
  final List<LocalHistoryData> rows = await database.history();
  final LocalHistoryData? local = _localRow(rows, seriesId, title);

  String resolvedSeriesId = seriesId;
  String resolvedEpisodeId = episodeId;
  int? forcedStartMs;

  final SeriesDetailDto? original = await _safeDetail(bridge, seriesId);
  if (_episodeById(original, episodeId) == null) {
    final SeriesCardDto? candidate = await _matchingCard(
      bridge,
      title,
      seriesId,
    );
    final SeriesDetailDto? candidateDetail = candidate == null
        ? null
        : await _safeDetail(bridge, candidate.id);
    final EpisodeRefDto? healed = _episodeById(candidateDetail, episodeId);
    if (candidate != null && candidateDetail != null && healed != null) {
      resolvedSeriesId = candidate.id;
      if (local != null) {
        // `local` may have been matched by title, so it can describe a
        // different episode than the one being resolved. Repairing the series
        // id must never attach this resume point to another episode.
        final bool sameEpisode = local.episodeId == episodeId;
        await database.saveHistory(
          seriesId: candidate.id,
          title: candidateDetail.title.isNotEmpty
              ? candidateDetail.title
              : title,
          coverUrl: candidateDetail.coverUrl.isNotEmpty
              ? candidateDetail.coverUrl
              : local.coverUrl,
          episodeId: sameEpisode ? healed.id : local.episodeId,
          // Never store the vendor's "missing" number 0: §2.3 reserves it for
          // legacy rows, so keep the number the row already had.
          // Never store the vendor's "missing" number 0: §2.3 reserves it for
          // legacy rows, so keep the number the row already had.
          episodeIndex: sameEpisode && healed.number > 0
              ? healed.number
              : local.episodeIndex,
          positionMs: local.positionMs,
          durationMs: local.durationMs,
          totalEpisodes: candidateDetail.totalEpisodes > 0
              ? candidateDetail.totalEpisodes
              : local.totalEpisodes,
          // Keep the row's recency: repairing an id is not a new viewing, so
          // a newer cloud row must still win the resume comparison below.
          updatedAtMs: local.updatedAtMs,
        );
      }
    } else {
      final bool useCandidate =
          candidateDetail != null && candidateDetail.episodes.isNotEmpty;
      final SeriesDetailDto? working = useCandidate
          ? candidateDetail
          : (original != null && original.episodes.isNotEmpty ? original : null);
      final EpisodeRefDto? fallback = working == null
          ? null
          : _episodeAtStoredNumber(working, local?.episodeIndex);
      if (fallback != null) {
        if (useCandidate && candidate != null) {
          resolvedSeriesId = candidate.id;
        }
        resolvedEpisodeId = fallback.id;
        forcedStartMs = 0;
      }
    }
  }

  final CloudProgressDto? cloud = await _cloudRow(
    bridge,
    credentialsJson,
    resolvedSeriesId,
    title,
  );

  final int startMs;
  if (forcedStartMs != null) {
    startMs = forcedStartMs;
  } else if (local != null &&
      (cloud == null || local.updatedAtMs >= cloud.readTimestampMs)) {
    startMs = local.positionMs;
  } else if (cloud != null) {
    startMs = cloud.currentPlayMs;
  } else {
    startMs = 0;
  }

  return PlaybackTarget(
    seriesId: resolvedSeriesId,
    episodeId: resolvedEpisodeId,
    startMs: startMs < 0 ? 0 : startMs,
  );
}

LocalHistoryData? _localRow(
  List<LocalHistoryData> rows,
  String seriesId,
  String title,
) {
  for (final LocalHistoryData row in rows) {
    if (row.seriesId == seriesId) return row;
  }
  final String normalized = normalizeHistoryTitle(title);
  if (normalized.isEmpty) return null;
  for (final LocalHistoryData row in rows) {
    if (normalizeHistoryTitle(row.title) == normalized) return row;
  }
  return null;
}

/// Episode the newest stored row for [seriesId] should resume, if any.
///
/// Local wins ties, matching [resolvePlaybackTarget]'s start-position rule so
/// the episode and its resume point always come from the same row.
Future<String?> _resumeEpisodeId({
  required Bridge bridge,
  required AppDatabase database,
  required String? credentialsJson,
  required String seriesId,
  required String title,
}) async {
  final LocalHistoryData? local = _localRow(
    await database.history(),
    seriesId,
    title,
  );
  final CloudProgressDto? cloud = await _cloudRow(
    bridge,
    credentialsJson,
    seriesId,
    title,
  );
  if (local == null) return cloud?.episodeId;
  if (cloud == null || local.updatedAtMs >= cloud.readTimestampMs) {
    return local.episodeId;
  }
  return cloud.episodeId;
}

Future<SeriesDetailDto?> _safeDetail(Bridge bridge, String seriesId) async {
  try {
    return await bridge.seriesDetail(seriesId: seriesId);
  } catch (error) {
    debugPrint('redfruit: series detail failed for $seriesId — $error');
    return null;
  }
}

Future<SeriesCardDto?> _matchingCard(
  Bridge bridge,
  String title,
  String seriesId,
) async {
  final String normalized = normalizeHistoryTitle(title);
  if (normalized.isEmpty) return null;
  try {
    final CatalogPageDto page = await bridge.search(query: title, page: 1);
    for (final SeriesCardDto card in page.items) {
      if (card.id == seriesId) continue;
      if (normalizeHistoryTitle(card.title) == normalized) return card;
    }
  } catch (error) {
    debugPrint('redfruit: history search failed for "$title" — $error');
  }
  return null;
}

Future<CloudProgressDto?> _cloudRow(
  Bridge bridge,
  String? credentialsJson,
  String seriesId,
  String title,
) async {
  if (credentialsJson == null) return null;
  final String normalized = normalizeHistoryTitle(title);
  try {
    final List<CloudProgressDto> rows = await bridge.cloudHistory(
      credentialsJson: credentialsJson,
    );
    CloudProgressDto? exact;
    CloudProgressDto? titleMatch;
    for (final CloudProgressDto row in rows) {
      if (row.seriesId == seriesId) {
        // Cloud history can hold several rows for one drama; only the newest
        // one may decide the resume point.
        if (exact == null || row.readTimestampMs > exact.readTimestampMs) {
          exact = row;
        }
        continue;
      }
      if (normalized.isNotEmpty &&
          normalizeHistoryTitle(row.title) == normalized) {
        if (titleMatch == null ||
            row.readTimestampMs > titleMatch.readTimestampMs) {
          titleMatch = row;
        }
      }
    }
    return exact ?? titleMatch;
  } catch (error) {
    debugPrint('redfruit: cloud history unavailable — $error');
  }
  return null;
}

EpisodeRefDto? _episodeById(SeriesDetailDto? detail, String episodeId) {
  if (detail == null) return null;
  for (final EpisodeRefDto episode in detail.episodes) {
    if (episode.id == episodeId) return episode;
  }
  return null;
}

EpisodeRefDto? _episodeAtStoredNumber(
  SeriesDetailDto detail,
  int? storedNumber,
) {
  if (detail.episodes.isEmpty) return null;
  if (storedNumber != null && storedNumber > 0) {
    for (final EpisodeRefDto episode in detail.episodes) {
      if (episode.number == storedNumber) return episode;
    }
  }
  return detail.episodes.first;
}
