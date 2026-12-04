// SPDX-License-Identifier: GPL-3.0-only
// Dart seam over the Rust engine. Nothing here talks to the network directly:
// every upstream call is delegated to Rust through the generated FRB bindings.

import '../bridge/api.dart' as ffi;
import '../bridge/dto.dart';

// Re-export the generated DTOs so UI code needs a single import.
export '../bridge/dto.dart';

/// Typed client for the Rust engine.
///
/// Every method maps 1:1 to a typed FFI function generated from
/// `crates/ffi/src/api.rs`: arguments and return values are real Dart types, so
/// a method rename or an argument change is a compile error instead of a
/// runtime JSON mismatch. Implementations must never log `credentialsJson`
/// values — credentials only ever travel from Rust to secure storage.
abstract class Bridge {
  /// Liveness probe: `"pong"` when the Rust side is loaded.
  Future<String> ping();

  /// Registers the cache dir and re-hydrates the stored device blob.
  Future<EngineInitDto> init({
    required String cacheDir,
    String? storedDeviceJson,
  });

  // -------------------------------------------------------------------------
  // Catalog
  // -------------------------------------------------------------------------

  Future<CatalogPageDto> homeFeed({required int page, String? cursor});

  Future<List<CategoryTabDto>> discoverCategories();

  Future<CatalogPageDto> discoverFeed({
    required String categoryId,
    String? topicId,
    required int page,
    String? cursor,
  });

  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  });

  Future<CatalogPageDto> search({required String query, required int page});

  Future<List<String>> suggest({required String query});

  Future<RankSelectorDto> rankingBoards({required String outer});

  Future<CatalogPageDto> ranking({
    required String board,
    String? subBoard,
    required int page,
  });

  Future<SeriesDetailDto> seriesDetail({required String seriesId});

  Future<List<RelatedWorkDto>> relatedWorks({required String seriesId});

  Future<CatalogPageDto> producerWorks({
    required String producerId,
    required String producerName,
    required int page,
  });

  // -------------------------------------------------------------------------
  // Playback
  // -------------------------------------------------------------------------

  Future<StreamLadderDto> resolveStream({
    required String videoId,
    required bool supportsHevc,
    required int maxHeight,
    required bool speculative,
  });

  Future<ActiveStreamDto> startStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  });

  Future<void> prewarmStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  });

  /// Background-downloads [videoId] to the on-disk LRU cache so a later
  /// `startStreamProxy` can promote it without network. Runs at most one
  /// concurrent preload; `cancelStreamPreload` stops it.
  Future<void> preloadStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  });

  /// Batch-prewarm a wave of episodes into the on-disk LRU cache with ONE
  /// model request: ids already complete on disk are skipped, the rest resolve
  /// through one batch POST and download through the same path the single
  /// preload uses. Runs at most one concurrent batch; `cancelStreamPreload`
  /// stops it.
  Future<void> preloadStreamsProxy({
    required List<String> videoIds,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  });

  /// Aborts the in-flight disk preload (if any). Completed files stay on disk.
  Future<void> cancelStreamPreload();

  Future<void> stopStreamProxy({required String token});

  Future<String> imageProxyUrl({required String rawHttpsUrl});

  // -------------------------------------------------------------------------
  // Phone input
  // -------------------------------------------------------------------------

  Future<PhoneInputSessionDto> startPhoneInput({required String lanIpv4});

  Future<PhoneInputPollDto?> pollPhoneInput({required String token});

  Future<bool> publishPhoneResults({
    required String token,
    required int seq,
    required List<PhoneResultItemDto> items,
    String? error,
  });

  Future<void> stopPhoneInput();

  // -------------------------------------------------------------------------
  // Social
  // -------------------------------------------------------------------------

  Future<CommentPageDto> comments({
    required String seriesId,
    required String episodeId,
    String? cursor,
  });

  Future<DanmakuWindowDto> timedDanmaku({
    required String seriesId,
    required String episodeId,
    required int startMs,
    required int durationMs,
    String? cursor,
  });

  // -------------------------------------------------------------------------
  // Account
  // -------------------------------------------------------------------------

  Future<QrSessionDto> qrBegin();

  Future<QrStatusDto> qrPoll({required String sessionToken});

  Future<AccountProfileDto> accountProfile({required String credentialsJson});

  Future<List<SeriesCardDto>> cloudFavorites({required String credentialsJson});

  Future<List<CloudProgressDto>> cloudHistory({required String credentialsJson});

  Future<List<SeriesCardDto>> cloudReservations({
    required String credentialsJson,
    required bool online,
  });

  Future<void> setCloudFavorite({
    required String credentialsJson,
    required String seriesId,
    required bool add,
  });

  Future<void> reserveUpcoming({
    required String credentialsJson,
    required String seriesId,
  });

  Future<void> uploadCloudProgress({
    required String credentialsJson,
    required CloudProgressDto progress,
    required int episodeCount,
  });

  Future<String> resetDeviceIdentity();

  // -------------------------------------------------------------------------
  // Diagnostics
  // -------------------------------------------------------------------------

  Future<DiagnosticsDto> diagnosticsSnapshot();

  Future<int> clearImageCache();

  Future<int> clearCoverCache();
}

/// Production bridge: a thin 1:1 wrapper over the generated FFI functions.
class FfiBridge implements Bridge {
  const FfiBridge();

  @override
  Future<String> ping() => ffi.ping();

  @override
  Future<EngineInitDto> init({
    required String cacheDir,
    String? storedDeviceJson,
  }) => ffi.init(cacheDir: cacheDir, storedDeviceJson: storedDeviceJson);

  @override
  Future<CatalogPageDto> homeFeed({required int page, String? cursor}) =>
      ffi.homeFeed(page: page, cursor: cursor);

  @override
  Future<List<CategoryTabDto>> discoverCategories() => ffi.discoverCategories();

  @override
  Future<CatalogPageDto> discoverFeed({
    required String categoryId,
    String? topicId,
    required int page,
    String? cursor,
  }) => ffi.discoverFeed(
    categoryId: categoryId,
    topicId: topicId,
    page: page,
    cursor: cursor,
  );

  @override
  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  }) => ffi.discoverFiltered(
    selections: selections,
    page: page,
    cursor: cursor,
    forceRefresh: forceRefresh,
  );

  @override
  Future<CatalogPageDto> search({required String query, required int page}) =>
      ffi.search(query: query, page: page);

  @override
  Future<List<String>> suggest({required String query}) =>
      ffi.suggest(query: query);

  @override
  Future<RankSelectorDto> rankingBoards({required String outer}) =>
      ffi.rankingBoards(outer: outer);

  @override
  Future<CatalogPageDto> ranking({
    required String board,
    String? subBoard,
    required int page,
  }) => ffi.ranking(board: board, subBoard: subBoard, page: page);

  @override
  Future<SeriesDetailDto> seriesDetail({required String seriesId}) =>
      ffi.seriesDetail(seriesId: seriesId);

  @override
  Future<List<RelatedWorkDto>> relatedWorks({required String seriesId}) =>
      ffi.relatedWorks(seriesId: seriesId);

  @override
  Future<CatalogPageDto> producerWorks({
    required String producerId,
    required String producerName,
    required int page,
  }) => ffi.producerWorks(
    producerId: producerId,
    producerName: producerName,
    page: page,
  );

  @override
  Future<StreamLadderDto> resolveStream({
    required String videoId,
    required bool supportsHevc,
    required int maxHeight,
    required bool speculative,
  }) => ffi.resolveStream(
    videoId: videoId,
    supportsHevc: supportsHevc,
    maxHeight: maxHeight,
    speculative: speculative,
  );

  @override
  Future<ActiveStreamDto> startStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  }) => ffi.startStreamProxy(
    videoId: videoId,
    maxQuality: maxQuality,
    supportsHevc: supportsHevc,
    maxHeight: maxHeight,
  );

  @override
  Future<void> prewarmStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  }) => ffi.prewarmStreamProxy(
    videoId: videoId,
    maxQuality: maxQuality,
    supportsHevc: supportsHevc,
    maxHeight: maxHeight,
  );

  @override
  Future<void> preloadStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  }) => ffi.preloadStreamProxy(
    videoId: videoId,
    maxQuality: maxQuality,
    supportsHevc: supportsHevc,
    maxHeight: maxHeight,
  );

  @override
  Future<void> preloadStreamsProxy({
    required List<String> videoIds,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  }) => ffi.preloadStreamsProxy(
    videoIds: videoIds,
    maxQuality: maxQuality,
    supportsHevc: supportsHevc,
    maxHeight: maxHeight,
  );

  @override
  Future<void> cancelStreamPreload() => ffi.cancelStreamPreload();

  @override
  Future<void> stopStreamProxy({required String token}) =>
      ffi.stopStreamProxy(token: token);

  @override
  Future<String> imageProxyUrl({required String rawHttpsUrl}) =>
      ffi.imageProxyUrl(rawHttpsUrl: rawHttpsUrl);

  @override
  Future<PhoneInputSessionDto> startPhoneInput({required String lanIpv4}) =>
      ffi.startPhoneInput(lanIpv4: lanIpv4);

  @override
  Future<PhoneInputPollDto?> pollPhoneInput({required String token}) =>
      ffi.pollPhoneInput(token: token);

  @override
  Future<bool> publishPhoneResults({
    required String token,
    required int seq,
    required List<PhoneResultItemDto> items,
    String? error,
  }) => ffi.publishPhoneResults(
    token: token,
    seq: seq,
    items: items,
    error: error,
  );

  @override
  Future<void> stopPhoneInput() => ffi.stopPhoneInput();

  @override
  Future<CommentPageDto> comments({
    required String seriesId,
    required String episodeId,
    String? cursor,
  }) => ffi.comments(
    seriesId: seriesId,
    episodeId: episodeId,
    cursor: cursor,
  );

  @override
  Future<DanmakuWindowDto> timedDanmaku({
    required String seriesId,
    required String episodeId,
    required int startMs,
    required int durationMs,
    String? cursor,
  }) => ffi.timedDanmaku(
    seriesId: seriesId,
    episodeId: episodeId,
    startMs: startMs,
    durationMs: durationMs,
    cursor: cursor,
  );

  @override
  Future<QrSessionDto> qrBegin() => ffi.qrBegin();

  @override
  Future<QrStatusDto> qrPoll({required String sessionToken}) =>
      ffi.qrPoll(sessionToken: sessionToken);

  @override
  Future<AccountProfileDto> accountProfile({required String credentialsJson}) =>
      ffi.accountProfile(credentialsJson: credentialsJson);

  @override
  Future<List<SeriesCardDto>> cloudFavorites({
    required String credentialsJson,
  }) => ffi.cloudFavorites(credentialsJson: credentialsJson);

  @override
  Future<List<CloudProgressDto>> cloudHistory({
    required String credentialsJson,
  }) => ffi.cloudHistory(credentialsJson: credentialsJson);

  @override
  Future<List<SeriesCardDto>> cloudReservations({
    required String credentialsJson,
    required bool online,
  }) => ffi.cloudReservations(
    credentialsJson: credentialsJson,
    online: online,
  );

  @override
  Future<void> setCloudFavorite({
    required String credentialsJson,
    required String seriesId,
    required bool add,
  }) => ffi.setCloudFavorite(
    credentialsJson: credentialsJson,
    seriesId: seriesId,
    add: add,
  );

  @override
  Future<void> reserveUpcoming({
    required String credentialsJson,
    required String seriesId,
  }) => ffi.reserveUpcoming(
    credentialsJson: credentialsJson,
    seriesId: seriesId,
  );

  @override
  Future<void> uploadCloudProgress({
    required String credentialsJson,
    required CloudProgressDto progress,
    required int episodeCount,
  }) => ffi.uploadCloudProgress(
    credentialsJson: credentialsJson,
    progress: progress,
    episodeCount: episodeCount,
  );

  @override
  Future<String> resetDeviceIdentity() => ffi.resetDeviceIdentity();

  @override
  Future<DiagnosticsDto> diagnosticsSnapshot() => ffi.diagnosticsSnapshot();

  @override
  Future<int> clearImageCache() => ffi.clearImageCache();

  @override
  Future<int> clearCoverCache() => ffi.clearCoverCache();
}
