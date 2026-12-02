// SPDX-License-Identifier: GPL-3.0-only
// Home carousel state: paged feed, resume points, related works, live preview.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/codec_probe.dart';
import '../../core/player/player_controller.dart';
import '../../core/player/player_factory.dart';
import '../../core/session.dart';
import '../../data/database.dart';
import '../../data/settings_store.dart';
import '../../di.dart';

/// Lifecycle of the first catalog page.
enum HomeFeedStatus { loading, ready, error }

/// Lifecycle of the `relatedWorks` lookup for the focused drama.
enum HomeRelatedStatus { idle, loading, ready, error }

/// Where the user left a series, merged from Drift and the cloud.
@immutable
class HomeResumePoint {
  const HomeResumePoint({
    required this.episodeId,
    required this.episodeIndex,
    required this.positionMs,
    required this.durationMs,
    this.totalEpisodes = 0,
  });

  /// Episode to reopen.
  final String episodeId;

  /// 1-based episode number shown in `Continue Ep N`.
  final int episodeIndex;

  final int positionMs;
  final int durationMs;
  final int totalEpisodes;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HomeResumePoint &&
          other.episodeId == episodeId &&
          other.episodeIndex == episodeIndex &&
          other.positionMs == positionMs &&
          other.durationMs == durationMs &&
          other.totalEpisodes == totalEpisodes;

  @override
  int get hashCode =>
      Object.hash(episodeId, episodeIndex, positionMs, durationMs, totalEpisodes);
}

/// Related works for the focused drama, including the failure that retries it.
@immutable
class HomeRelatedState {
  const HomeRelatedState({
    this.status = HomeRelatedStatus.idle,
    this.items = const <RelatedWorkDto>[],
    this.seriesId,
  });

  final HomeRelatedStatus status;
  final List<RelatedWorkDto> items;

  /// Which drama the answer belongs to; stale answers are never published.
  final String? seriesId;

  bool get canRetry => status == HomeRelatedStatus.error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HomeRelatedState &&
          other.status == status &&
          other.seriesId == seriesId &&
          listEquals(other.items, items);

  @override
  int get hashCode => Object.hash(status, seriesId, Object.hashAll(items));
}

/// Everything the Home screen renders.
@immutable
class HomeState {
  const HomeState({
    this.items = const <SeriesCardDto>[],
    this.index = 0,
    this.status = HomeFeedStatus.loading,
    this.page = 0,
    this.hasMore = false,
    this.loadingMore = false,
    this.errorMessage,
    this.resume,
    this.favorite = false,
    this.related = const HomeRelatedState(),
    this.playerState = PlayerLifecycle.idle,
    this.hasPreview = false,
    this.previewOpened = false,
  });

  /// Every drama loaded so far (page 1, then appended pages).
  final List<SeriesCardDto> items;

  /// Focused drama index inside [items].
  final int index;

  final HomeFeedStatus status;
  final int page;
  final bool hasMore;
  final bool loadingMore;
  final String? errorMessage;

  /// Resume point for the focused drama, when one exists locally or in cloud.
  final HomeResumePoint? resume;

  /// Whether the focused drama is favourited.
  final bool favorite;

  final HomeRelatedState related;

  /// Mirrors the preview player so the synopsis can hide while video plays.
  final PlayerLifecycle playerState;

  /// A stream proxy token is live for the focused drama.
  final bool hasPreview;

  /// The preview player was actually opened for the focused drama.
  final bool previewOpened;

  SeriesCardDto? get current =>
      index >= 0 && index < items.length ? items[index] : null;

  SeriesCardDto? get previousDrama => index > 0 ? items[index - 1] : null;

  SeriesCardDto? get nextDrama =>
      index + 1 < items.length ? items[index + 1] : null;

  HomeState copyWith({
    List<SeriesCardDto>? items,
    int? index,
    HomeFeedStatus? status,
    int? page,
    bool? hasMore,
    bool? loadingMore,
    String? errorMessage,
    bool clearError = false,
    HomeResumePoint? resume,
    bool clearResume = false,
    bool? favorite,
    HomeRelatedState? related,
    PlayerLifecycle? playerState,
    bool? hasPreview,
    bool? previewOpened,
  }) {
    return HomeState(
      items: items ?? this.items,
      index: index ?? this.index,
      status: status ?? this.status,
      page: page ?? this.page,
      hasMore: hasMore ?? this.hasMore,
      loadingMore: loadingMore ?? this.loadingMore,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      resume: clearResume ? null : (resume ?? this.resume),
      favorite: favorite ?? this.favorite,
      related: related ?? this.related,
      playerState: playerState ?? this.playerState,
      hasPreview: hasPreview ?? this.hasPreview,
      previewOpened: previewOpened ?? this.previewOpened,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HomeState &&
          listEquals(other.items, items) &&
          other.index == index &&
          other.status == status &&
          other.page == page &&
          other.hasMore == hasMore &&
          other.loadingMore == loadingMore &&
          other.errorMessage == errorMessage &&
          other.resume == resume &&
          other.favorite == favorite &&
          other.related == related &&
          other.playerState == playerState &&
          other.hasPreview == hasPreview &&
          other.previewOpened == previewOpened;

  @override
  int get hashCode => Object.hash(
        Object.hashAll(items),
        index,
        status,
        page,
        hasMore,
        loadingMore,
        errorMessage,
        resume,
        favorite,
        related,
        playerState,
        hasPreview,
        previewOpened,
      );
}

/// Drives the Home carousel: catalog paging, resume, previews and history.
///
/// Ownership rules that keep leaving Home safe:
///  * [detach] flips the disposal flag before it removes the player listener,
///    so a snapshot delivered mid-teardown can never publish again;
///  * the final checkpoint is written after the listener is gone;
///  * every publish goes through [_publish], which is a no-op once detached.
class HomeController extends StateNotifier<HomeState> {
  HomeController(this._ref) : super(const HomeState()) {
    _ref.onDispose(() => _refDisposed = true);
  }

  final Ref _ref;

  Bridge get _bridge => _ref.read(bridgeProvider);
  AppDatabase get _database => _ref.read(databaseProvider);
  PlayerController get _player => _ref.read(playerControllerProvider);

  StreamSubscription<PlayerSnapshot>? _playerSubscription;
  Timer? _dwellTimer;
  Timer? _previewDebounceTimer;
  Timer? _progressTimer;

  int _feedGeneration = 0;
  int _previewGeneration = 0;
  int _relatedGeneration = 0;
  bool _feedInFlight = false;
  bool _disposed = false;
  bool _refDisposed = false;
  ({String token, String url})? _activeStream;
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  String? _previewEpisodeId;
  int _previewEpisodeNumber = 1;
  CodecProbeResult? _probeResult;

  /// How long Left/Right moves settle before kicking off `startStreamProxy`.
  static const Duration previewDebounce = Duration(milliseconds: 250);

  /// How long the focused drama must stay put before related works/prewarm.
  static const Duration dwell = Duration(milliseconds: 400);

  /// How often a ready preview writes its checkpoint.
  static const Duration progressInterval = Duration(seconds: 5);

  // ---------------------------------------------------------------------------
  // Screen lifecycle
  // ---------------------------------------------------------------------------

  /// Binds the screen: starts listening to the player and loads the feed once.
  void attach() {
    _disposed = false;
    _playerSubscription ??= _player.snapshots.listen(_onSnapshot);
    // Deferred so the first publish never runs inside a widget life-cycle.
    Future<void>.microtask(() {
      if (_disposed) return;
      if (state.items.isNotEmpty) {
        unawaited(_enterIndex(state.index));
        return;
      }
      unawaited(_loadFirstPage());
    });
  }

  /// Releases the preview, timers and listener; safe to call more than once.
  void detach() {
    if (_disposed) return;
    // 1. Stop every inbound callback and pause playback before touching the database.
    _disposed = true;
    _dwellTimer?.cancel();
    _dwellTimer = null;
    _previewDebounceTimer?.cancel();
    _previewDebounceTimer = null;
    _progressTimer?.cancel();
    _progressTimer = null;
    final subscription = _playerSubscription;
    _playerSubscription = null;
    unawaited(subscription?.cancel() ?? Future<void>.value());
    unawaited(_player.pause());

    // 2. Snapshot what the final checkpoint needs, then write it.
    final card = state.current;
    final snapshot = _snapshot;
    final episodeId = _previewEpisodeId;
    final episodeNumber = _previewEpisodeNumber;
    final stream = _activeStream;
    _activeStream = null;
    if (card != null) {
      unawaited(_writeHistory(card, snapshot, episodeId, episodeNumber));
    }
    if (stream != null) unawaited(_stopStream(stream.token));
    Future<void>.microtask(() {
      if (_refDisposed || !_disposed) return;
      _ref.read(videoPlayingProvider.notifier).setTransitioning(false);
    });
  }

  @override
  void dispose() {
    _refDisposed = true;
    detach();
    super.dispose();
  }

  void _setPreviewTransitioning(bool value) {
    if (_refDisposed) return;
    _ref.read(videoPlayingProvider.notifier).setTransitioning(value);
  }

  /// Publishes only while the screen is attached, so teardown never recurses.
  void _publish(HomeState next) {
    if (_disposed) return;
    state = next;
  }

  // ---------------------------------------------------------------------------
  // Catalog
  // ---------------------------------------------------------------------------

  Future<void> _loadFirstPage() async {
    if (_feedInFlight) return;
    _feedInFlight = true;
    final generation = ++_feedGeneration;
    _publish(
      state.copyWith(
        status: HomeFeedStatus.loading,
        clearError: true,
      ),
    );
    CatalogPageDto? page;
    Object? failure;
    try {
      page = await _bridge.homeFeed(page: 1);
    } catch (error) {
      failure = error;
    }
    _feedInFlight = false;
    if (_disposed || generation != _feedGeneration) return;
    if (page == null) {
      _publish(
        state.copyWith(
          status: HomeFeedStatus.error,
          errorMessage: failure?.toString() ?? '',
        ),
      );
      return;
    }
    _publish(
      state.copyWith(
        items: page.items,
        page: 1,
        hasMore: page.hasMore,
        status: HomeFeedStatus.ready,
        clearError: true,
      ),
    );
    if (page.items.isEmpty) return;
    await _enterIndex(0);
  }

  /// Retries a failed first page (OK on the error card).
  Future<void> retryFeed() => _loadFirstPage();

  /// Fetches the next page once focus is within three cards of the end.
  Future<void> _maybeFetchNextPage(int index) async {
    if (!state.hasMore || state.loadingMore) return;
    if (state.items.isNotEmpty && index < state.items.length - 3) return;
    final generation = _feedGeneration;
    final nextPage = state.page + 1;
    _publish(state.copyWith(loadingMore: true));
    try {
      final page = await _bridge.homeFeed(page: nextPage);
      if (_disposed || generation != _feedGeneration) return;
      final known = state.items.map((SeriesCardDto card) => card.id).toSet();
      final merged = <SeriesCardDto>[
        ...state.items,
        ...page.items.where((SeriesCardDto card) => !known.contains(card.id)),
      ];
      _publish(
        state.copyWith(
          items: merged,
          page: nextPage,
          hasMore: page.hasMore,
          loadingMore: false,
        ),
      );
    } catch (_) {
      if (_disposed || generation != _feedGeneration) return;
      _publish(state.copyWith(loadingMore: false));
    }
  }

  /// Moves the carousel one drama to the right (no wrap-around).
  void nextDrama() => _moveBy(1);

  /// Moves the carousel one drama to the left (no wrap-around).
  void previousDrama() => _moveBy(-1);

  void _moveBy(int delta) {
    if (state.items.isEmpty) return;
    final target = (state.index + delta).clamp(0, state.items.length - 1);
    if (target == state.index) return;
    unawaited(_enterIndex(target, debouncePreview: true));
  }

  Future<void> _enterIndex(int index, {bool debouncePreview = false}) async {
    final items = state.items;
    if (items.isEmpty) return;
    final target = index.clamp(0, items.length - 1);
    final card = items[target];
    final generation = ++_previewGeneration;
    _dwellTimer?.cancel();
    _dwellTimer = null;
    _previewDebounceTimer?.cancel();
    _previewDebounceTimer = null;
    _stopProgressTimer();

    final switchingDrama = state.current?.id != card.id;
    final autoPlay = _ref.read(settingsProvider).homeAutoPlay;
    if (switchingDrama) {
      if (state.previewOpened || _player.current.isActive) {
        // Pause the outgoing 1080p decoder immediately so it does not contend
        // with stream resolution or the incoming video.
        unawaited(_player.pause());
      }
      if (autoPlay) _setPreviewTransitioning(true);
      final outgoing = state.current;
      if (outgoing != null) {
        unawaited(
          _writeHistory(
            outgoing,
            _snapshot,
            _previewEpisodeId ?? outgoing.firstEpisodeId,
            _previewEpisodeNumber,
          ),
        );
      }
    }

    _previewEpisodeId = null;
    _previewEpisodeNumber = 1;
    _publish(
      state.copyWith(
        index: target,
        clearResume: true,
        favorite: false,
        related: const HomeRelatedState(),
        playerState: switchingDrama ? PlayerLifecycle.idle : state.playerState,
        hasPreview: false,
        previewOpened: false,
      ),
    );

    unawaited(_maybeFetchNextPage(target));
    unawaited(_loadFavorite(card, generation));

    final localResume = await _resolveLocalResume(card);
    if (_disposed || generation != _previewGeneration) return;
    var activeResume = localResume;
    _previewEpisodeId = activeResume?.episodeId ?? card.firstEpisodeId;
    _previewEpisodeNumber = activeResume?.episodeIndex ?? 1;
    _publish(
      state.copyWith(resume: activeResume, clearResume: activeResume == null),
    );

    if (debouncePreview) {
      unawaited(
        _refreshCloudResume(card, localResume, generation).then((updated) {
          if (updated != null && !_disposed && generation == _previewGeneration) {
            activeResume = updated;
          }
        }),
      );
      _previewDebounceTimer = Timer(previewDebounce, () {
        if (_disposed || generation != _previewGeneration) return;
        unawaited(_startPreview(card, activeResume, generation));
      });
      _scheduleDwell(card, generation);
      return;
    }

    // Initial load: check cloud resume if signed in, then start immediately.
    final cloudResume = await _refreshCloudResume(card, localResume, generation);
    if (_disposed || generation != _previewGeneration) return;
    if (cloudResume != null) activeResume = cloudResume;
    await _startPreview(card, activeResume, generation);
    if (_disposed || generation != _previewGeneration) return;
    _scheduleDwell(card, generation);
  }

  // ---------------------------------------------------------------------------
  // Resume + favourites
  // ---------------------------------------------------------------------------

  Future<void> _loadFavorite(SeriesCardDto card, int generation) async {
    final favorite = await _resolveFavorite(card);
    if (_disposed || generation != _previewGeneration) return;
    _publish(state.copyWith(favorite: favorite));
  }

  Future<HomeResumePoint?> _resolveLocalResume(SeriesCardDto card) async {
    var stamp = -1;
    HomeResumePoint? best;
    try {
      final rows = await _database.history();
      for (final row in rows) {
        if (row.seriesId != card.id || row.positionMs <= 0) continue;
        if (row.updatedAtMs < stamp) continue;
        stamp = row.updatedAtMs;
        best = HomeResumePoint(
          episodeId: row.episodeId,
          episodeIndex: row.episodeIndex,
          positionMs: row.positionMs,
          durationMs: row.durationMs,
          totalEpisodes: row.totalEpisodes,
        );
      }
    } catch (_) {
      // A broken local row must never block the carousel.
    }
    return best;
  }

  Future<HomeResumePoint?> _refreshCloudResume(
    SeriesCardDto card,
    HomeResumePoint? localBest,
    int generation,
  ) async {
    final credentials = _ref.read(sessionProvider).credentialsJson;
    if (credentials == null) return localBest;
    var stamp = -1;
    HomeResumePoint? best = localBest;
    try {
      final cloud = await _bridge.cloudHistory(credentialsJson: credentials);
      for (final row in cloud) {
        if (row.seriesId != card.id || row.currentPlayMs <= 0) continue;
        if (row.readTimestampMs < stamp) continue;
        stamp = row.readTimestampMs;
        best = HomeResumePoint(
          episodeId: row.episodeId,
          episodeIndex: row.vidIndex + 1,
          positionMs: row.currentPlayMs,
          durationMs: row.totalMs,
        );
      }
    } catch (_) {
      // Cloud history is best-effort; the local row still wins.
    }
    if (_disposed || generation != _previewGeneration) return best;
    if (best != null && best != state.resume) {
      _previewEpisodeId = best.episodeId;
      _previewEpisodeNumber = best.episodeIndex;
      _publish(state.copyWith(resume: best));
    }
    return best;
  }

  Future<bool> _resolveFavorite(SeriesCardDto card) async {
    try {
      final rows = await _database.favorites();
      if (rows.any((LocalFavorite row) => row.seriesId == card.id)) return true;
    } catch (_) {
      // Fall through to the cloud answer.
    }
    final credentials = _ref.read(sessionProvider).credentialsJson;
    if (credentials == null) return false;
    try {
      final cloud = await _bridge.cloudFavorites(credentialsJson: credentials);
      return cloud.any((SeriesCardDto item) => item.id == card.id);
    } catch (_) {
      return false;
    }
  }

  /// Adds or removes the focused drama, mirroring the row into Drift.
  Future<void> toggleFavorite() async {
    final card = state.current;
    if (card == null) return;
    final add = !state.favorite;
    final credentials = _ref.read(sessionProvider).credentialsJson;
    try {
      if (credentials != null) {
        await _bridge.setCloudFavorite(
          credentialsJson: credentials,
          seriesId: card.id,
          add: add,
        );
      }
      if (add) {
        await _database.addFavorite(
          seriesId: card.id,
          title: card.title,
          coverUrl: card.coverUrl,
          badge: card.badge,
          episodeCount: card.episodeCount,
        );
      } else {
        await _database.removeFavorite(card.id);
      }
      _publish(state.copyWith(favorite: add));
    } catch (_) {
      // Keep the previous state so the capsule never lies about the account.
    }
  }

  // ---------------------------------------------------------------------------
  // Related works
  // ---------------------------------------------------------------------------

  void _scheduleDwell(SeriesCardDto card, int generation) {
    _dwellTimer?.cancel();
    final relatedGeneration = ++_relatedGeneration;
    _dwellTimer = Timer(dwell, () {
      if (_disposed || generation != _previewGeneration) return;
      unawaited(_fetchRelated(card.id, relatedGeneration));
      unawaited(_prewarmAdjacent(generation));
    });
  }

  /// Re-queries related works after a retryable failure.
  void retryRelated() {
    final card = state.current;
    if (card == null) return;
    final generation = ++_relatedGeneration;
    unawaited(_fetchRelated(card.id, generation));
  }

  Future<void> _fetchRelated(String seriesId, int generation) async {
    _publish(
      state.copyWith(
        related: HomeRelatedState(
          status: HomeRelatedStatus.loading,
          seriesId: seriesId,
        ),
      ),
    );
    try {
      final items = await _bridge.relatedWorks(seriesId: seriesId);
      if (_disposed ||
          generation != _relatedGeneration ||
          state.current?.id != seriesId) {
        return;
      }
      _publish(
        state.copyWith(
          related: HomeRelatedState(
            status: HomeRelatedStatus.ready,
            items: items,
            seriesId: seriesId,
          ),
        ),
      );
    } catch (_) {
      if (_disposed ||
          generation != _relatedGeneration ||
          state.current?.id != seriesId) {
        return;
      }
      _publish(
        state.copyWith(
          related: HomeRelatedState(
            status: HomeRelatedStatus.error,
            seriesId: seriesId,
          ),
        ),
      );
    }
  }

  Future<void> _prewarmAdjacent(int generation) async {
    final settings = _ref.read(settingsProvider);
    final probe = await _probe();
    if (_disposed || generation != _previewGeneration) return;
    final candidates = <SeriesCardDto?>[state.nextDrama, state.previousDrama];
    for (final candidate in candidates) {
      final videoId = candidate?.firstEpisodeId;
      if (candidate == null || videoId == null || videoId.isEmpty) continue;
      if (_disposed || generation != _previewGeneration) return;
      try {
        await _bridge.prewarmStreamProxy(
          videoId: videoId,
          maxQuality: settings.defaultQuality,
          supportsHevc: probe.supportsHevc,
          maxHeight: 1080,
        );
      } catch (_) {
        // Warming is speculative; failures must stay invisible.
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Preview playback
  // ---------------------------------------------------------------------------

  Future<CodecProbeResult> _probe() async {
    final cached = _probeResult;
    if (cached != null) return cached;
    CodecProbeResult result;
    try {
      result = await _ref.read(codecProbeProvider).probe();
    } catch (_) {
      result = CodecProbeResult.unavailable;
    }
    _probeResult = result;
    return result;
  }

  Future<void> _startPreview(
    SeriesCardDto card,
    HomeResumePoint? resume,
    int generation,
  ) async {
    final videoId = card.firstEpisodeId;
    if (videoId == null || videoId.isEmpty) {
      _setPreviewTransitioning(false);
      _publish(state.copyWith(hasPreview: false));
      return;
    }
    final settings = _ref.read(settingsProvider);
    final probe = await _probe();
    if (_disposed || generation != _previewGeneration) return;

    ActiveStreamDto? stream;
    try {
      stream = await _bridge.startStreamProxy(
        videoId: videoId,
        maxQuality: settings.defaultQuality,
        supportsHevc: probe.supportsHevc,
        maxHeight: 1080,
      );
    } catch (_) {
      stream = null;
    }
    if (_disposed || generation != _previewGeneration) {
      if (stream != null) unawaited(_stopStream(stream.token));
      return;
    }

    final previous = _activeStream;
    _activeStream =
        stream == null ? null : (token: stream.token, url: stream.localUrl);
    if (previous != null) unawaited(_stopStream(previous.token));
    _publish(
      state.copyWith(hasPreview: stream != null, previewOpened: false),
    );
    if (stream == null || !settings.homeAutoPlay) {
      _setPreviewTransitioning(false);
      return;
    }
    await _openPreview(stream.localUrl, resume, generation);
  }

  Future<void> _openPreview(
    String localUrl,
    HomeResumePoint? resume,
    int generation,
  ) async {
    if (_disposed || generation != _previewGeneration) return;
    _publish(state.copyWith(previewOpened: true));
    await _player.open(
      localUrl,
      startAt: Duration(milliseconds: resume?.positionMs ?? 0),
      autoPlay: true,
    );
    if (generation == _previewGeneration) {
      _setPreviewTransitioning(false);
    }
  }

  /// Opens (or re-opens) the focused drama: OK on the hero when paused,
  /// or after the `homeAutoPlay` poster has been waiting for a press.
  Future<void> activatePreview() async {
    final card = state.current;
    if (card == null) return;
    final stream = _activeStream;
    final generation = _previewGeneration;
    if (stream != null) {
      await _openPreview(stream.url, state.resume, generation);
      return;
    }
    await _restartPreview();
  }

  /// Rebuilds the stream for the focused drama after a player or proxy error.
  Future<void> _restartPreview() async {
    final card = state.current;
    if (card == null) return;
    final generation = ++_previewGeneration;
    _dwellTimer?.cancel();
    _dwellTimer = null;
    final previous = _activeStream;
    _activeStream = null;
    if (previous != null) unawaited(_stopStream(previous.token));
    _publish(state.copyWith(hasPreview: false, previewOpened: false));
    await _startPreview(card, state.resume, generation);
    if (_disposed || generation != _previewGeneration) return;
    _scheduleDwell(card, generation);
  }

  Future<void> _stopStream(String token) async {
    try {
      await _bridge.stopStreamProxy(token: token);
    } catch (_) {
      // A dead proxy token is not worth surfacing.
    }
  }

  void _onSnapshot(PlayerSnapshot snapshot) {
    _snapshot = snapshot;
    if (_disposed) return;
    _publish(state.copyWith(playerState: snapshot.state));
    switch (snapshot.state) {
      case PlayerLifecycle.playing:
        _startProgressTimer();
      case PlayerLifecycle.paused:
        _stopProgressTimer();
        unawaited(_saveCurrentProgress());
      case PlayerLifecycle.completed:
        _stopProgressTimer();
        unawaited(_handleCompleted());
      case PlayerLifecycle.error:
        _stopProgressTimer();
      case PlayerLifecycle.loading:
      case PlayerLifecycle.buffering:
      case PlayerLifecycle.idle:
        _stopProgressTimer();
    }
  }

  Future<void> _handleCompleted() async {
    final card = state.current;
    if (card == null) return;
    final settings = _ref.read(settingsProvider);
    if (!settings.autoNextEpisode) {
      await _saveCurrentProgress();
      return;
    }
    final generation = _previewGeneration;
    final playingEpisodeId = _previewEpisodeId;
    SeriesDetailDto detail;
    try {
      detail = await _bridge.seriesDetail(seriesId: card.id);
    } catch (_) {
      return;
    }
    if (_disposed || generation != _previewGeneration) return;
    EpisodeRefDto? nextEpisode;
    for (var i = 0; i < detail.episodes.length; i++) {
      if (detail.episodes[i].id == playingEpisodeId &&
          i + 1 < detail.episodes.length) {
        nextEpisode = detail.episodes[i + 1];
        break;
      }
    }
    if (nextEpisode == null) {
      await _saveCurrentProgress();
      return;
    }
    final probe = await _probe();
    if (_disposed || generation != _previewGeneration) return;
    ActiveStreamDto? stream;
    try {
      stream = await _bridge.startStreamProxy(
        videoId: nextEpisode.id,
        maxQuality: settings.defaultQuality,
        supportsHevc: probe.supportsHevc,
        maxHeight: 1080,
      );
    } catch (_) {
      stream = null;
    }
    if (stream == null) return;
    if (_disposed || generation != _previewGeneration) {
      unawaited(_stopStream(stream.token));
      return;
    }
    final previous = _activeStream;
    _activeStream = (token: stream.token, url: stream.localUrl);
    _previewEpisodeId = nextEpisode.id;
    _previewEpisodeNumber = nextEpisode.number;
    if (previous != null) unawaited(_stopStream(previous.token));
    _publish(state.copyWith(previewOpened: true));
    await _player.open(stream.localUrl, autoPlay: true);
  }

  // ---------------------------------------------------------------------------
  // Progress
  // ---------------------------------------------------------------------------

  /// Writes the current checkpoint, e.g. right before navigating away.
  Future<void> flushProgress() => _saveCurrentProgress();

  Future<void> _saveCurrentProgress() async {
    final card = state.current;
    if (card == null) return;
    await _writeHistory(
      card,
      _snapshot,
      _previewEpisodeId ?? card.firstEpisodeId,
      _previewEpisodeNumber,
    );
  }

  /// Only a ready picture may write: loading, idle and failed streams never do.
  static bool _playbackReady(PlayerSnapshot snapshot) {
    final playing =
        snapshot.state == PlayerLifecycle.playing ||
        snapshot.state == PlayerLifecycle.paused ||
        snapshot.state == PlayerLifecycle.buffering ||
        snapshot.state == PlayerLifecycle.completed;
    return playing &&
        snapshot.duration > Duration.zero &&
        snapshot.position > Duration.zero;
  }

  Future<void> _writeHistory(
    SeriesCardDto card,
    PlayerSnapshot snapshot,
    String? episodeId,
    int episodeNumber,
  ) async {
    if (!_playbackReady(snapshot)) return;
    final resolvedEpisode = episodeId ?? card.firstEpisodeId;
    if (resolvedEpisode == null || resolvedEpisode.isEmpty) return;
    try {
      await _database.saveHistory(
        seriesId: card.id,
        title: card.title,
        coverUrl: card.coverUrl,
        episodeId: resolvedEpisode,
        episodeIndex: episodeNumber,
        positionMs: snapshot.position.inMilliseconds,
        durationMs: snapshot.duration.inMilliseconds,
        totalEpisodes: card.episodeCount,
      );
    } catch (_) {
      return;
    }
  }

  void _startProgressTimer() {
    if (_disposed || _progressTimer != null) return;
    _progressTimer = Timer.periodic(progressInterval, (_) {
      unawaited(_saveCurrentProgress());
    });
  }

  void _stopProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = null;
  }
}

/// The Home screen's state; created once per screen and detached on dispose.
final homeControllerProvider =
    StateNotifierProvider<HomeController, HomeState>(
  (Ref ref) => HomeController(ref),
);
