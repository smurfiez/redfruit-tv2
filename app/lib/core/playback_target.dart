// SPDX-License-Identifier: GPL-3.0-only
// Resolves a history row to a playable target, healing dead upstream ids.

import 'package:flutter/foundation.dart';

import '../data/database.dart';
import 'bridge.dart';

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
        await database.saveHistory(
          seriesId: candidate.id,
          title: candidateDetail.title.isNotEmpty
              ? candidateDetail.title
              : title,
          coverUrl: candidateDetail.coverUrl.isNotEmpty
              ? candidateDetail.coverUrl
              : local.coverUrl,
          episodeId: healed.id,
          episodeIndex: healed.number,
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
    CloudProgressDto? titleMatch;
    for (final CloudProgressDto row in rows) {
      if (row.seriesId == seriesId) return row;
      if (titleMatch == null &&
          normalized.isNotEmpty &&
          normalizeHistoryTitle(row.title) == normalized) {
        titleMatch = row;
      }
    }
    return titleMatch;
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
