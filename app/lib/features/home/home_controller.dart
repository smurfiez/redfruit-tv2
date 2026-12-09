// SPDX-License-Identifier: GPL-3.0-only
// Home carousel state: paged feed, resume points and live preview.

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
  int get hashCode => Object.hash(
    episodeId,
    episodeIndex,
    positionMs,
    durationMs,
    totalEpisodes,
  );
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

  /// Mirrors the preview player so the hero surface can show video.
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
    playerState,
    hasPreview,
    previewOpened,
  );
}

/// Drives the Home carousel: catalog paging, resume and previews.
///
/// The Home preview is read-only for history: it resolves resume points but
/// never writes one, so browsing the carousel cannot create watch history.
///
/// Ownership rules that keep leaving Home safe:
///  * [detach] flips the disposal flag before it removes the player listener,
///    so a snapshot delivered mid-teardown can never publish again;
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

  int _feedGeneration = 0;
  int _previewGeneration = 0;
  bool _feedInFlight = false;
  bool _disposed = false;
  bool _refDisposed = false;
  ({String token, String url})? _activeStream;
  String? _previewEpisodeId;
  CodecProbeResult? _probeResult;

  /// How long Left/Right moves settle before kicking off `startStreamProxy`.
  static const Duration previewDebounce = Duration(milliseconds: 250);

  /// Decode-height ceiling for the Home preview.
  ///
  /// The hero surface is only ~712 px tall and the preview is muted, so 1080p
  /// is wasted work: the 32-bit TV HEVC decoder drops frames at 1080p (Home
  /// windowed playback measured ~25 fps vs fullscreen's locked 30 fps), which
  /// reads as lag on the higher-bitrate dramas. 720p keeps the carousel smooth
  /// and still matches the hero's height. The fullscreen player keeps 1080p.
  static const int previewMaxHeight = 720;

  /// How long the focused drama must stay put before related works/prewarm.
  static const Duration dwell = Duration(milliseconds: 400);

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
    // 1. Stop every inbound callback and pause playback before touching the
    // stream proxy.
    _disposed = true;
    _dwellTimer?.cancel();
    _dwellTimer = null;
    _previewDebounceTimer?.cancel();
    _previewDebounceTimer = null;
    final subscription = _playerSubscription;
    _playerSubscription = null;
    unawaited(subscription?.cancel() ?? Future<void>.value());
    unawaited(_player.pause());

    // 2. Release the preview stream, then clear the transitioning flag.
    final stream = _activeStream;
    _activeStream = null;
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
    _publish(state.copyWith(status: HomeFeedStatus.loading, clearError: true));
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

  /// Jumps straight to [index] (phone reels swipe, page controller callback).
  ///
  /// No-op when the feed is empty or the index is already focused, so a
  /// PageView that echoes the current page never re-enters it.
  void selectIndex(int index) {
    if (state.items.isEmpty) return;
    final target = index.clamp(0, state.items.length - 1);
    if (target == state.index) return;
    unawaited(_enterIndex(target, debouncePreview: true));
  }

  /// Re-fetches page 1 and returns to the first drama (D-pad Down refresh).
  ///
  /// Duplicate presses while a refresh is in flight are ignored. The outgoing
  /// preview is paused and torn down, and a compact loading state keeps
  /// [items] mounted over the hero so `_heroNode` never loses focus while the
  /// new batch fetches.
  Future<void> refreshFeed() async {
    if (state.status == HomeFeedStatus.loading) return;
    _feedInFlight = false;
    final generation = ++_feedGeneration;
    // Any in-flight preview for the old batch is now stale.
    _previewGeneration++;
    // Stop every scheduled callback of the outgoing batch.
    _dwellTimer?.cancel();
    _dwellTimer = null;
    _previewDebounceTimer?.cancel();
    _previewDebounceTimer = null;
    if (state.previewOpened || _player.current.isActive) {
      // Pause the outgoing decoder immediately so it does not contend with
      // the incoming batch's preview.
      unawaited(_player.pause());
    }
    final stream = _activeStream;
    _activeStream = null;
    if (stream != null) unawaited(_stopStream(stream.token));
    _setPreviewTransitioning(false);
    _previewEpisodeId = null;
    _publish(
      state.copyWith(
        status: HomeFeedStatus.loading,
        index: 0,
        clearResume: true,
        clearError: true,
        playerState: PlayerLifecycle.idle,
        hasPreview: false,
        previewOpened: false,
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

  /// Phone reels: the shared surface tap toggles the preview play state.
  Future<void> togglePreviewPlayPause() async {
    if (state.playerState == PlayerLifecycle.playing) {
      await _player.pause();
      return;
    }
    if (state.previewOpened) {
      await _player.play();
      return;
    }
    final stream = _activeStream;
    if (stream != null) {
      await _openPreview(stream.url, state.resume, _previewGeneration);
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

    final switchingDrama = state.current?.id != card.id;
    final autoPlay = _ref.read(settingsProvider).homeAutoPlay;
    if (switchingDrama) {
      if (state.previewOpened || _player.current.isActive) {
        // Pause the outgoing 1080p decoder immediately so it does not contend
        // with stream resolution or the incoming video.
        unawaited(_player.pause());
      }
      if (autoPlay) _setPreviewTransitioning(true);
    }

    _previewEpisodeId = null;
    _publish(
      state.copyWith(
        index: target,
        clearResume: true,
        playerState: switchingDrama ? PlayerLifecycle.idle : state.playerState,
        hasPreview: false,
        previewOpened: false,
      ),
    );

    unawaited(_maybeFetchNextPage(target));

    final localResume = await _resolveLocalResume(card);
    if (_disposed || generation != _previewGeneration) return;
    var activeResume = localResume;
    _previewEpisodeId = activeResume?.episodeId ?? card.firstEpisodeId;
    _publish(
      state.copyWith(resume: activeResume, clearResume: activeResume == null),
    );

    if (debouncePreview) {
      unawaited(
        _refreshCloudResume(card, localResume, generation).then((updated) {
          if (updated != null &&
              !_disposed &&
              generation == _previewGeneration) {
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
    final cloudResume = await _refreshCloudResume(
      card,
      localResume,
      generation,
    );
    if (_disposed || generation != _previewGeneration) return;
    if (cloudResume != null) activeResume = cloudResume;
    await _startPreview(card, activeResume, generation);
    if (_disposed || generation != _previewGeneration) return;
    _scheduleDwell(card, generation);
  }

  // ---------------------------------------------------------------------------
  // Resume
  // ---------------------------------------------------------------------------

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
      _publish(state.copyWith(resume: best));
    }
    return best;
  }

  // ---------------------------------------------------------------------------
  // Preview prewarm
  // ---------------------------------------------------------------------------

  void _scheduleDwell(SeriesCardDto card, int generation) {
    _dwellTimer?.cancel();
    _dwellTimer = Timer(dwell, () {
      if (_disposed || generation != _previewGeneration) return;
      unawaited(_prewarmAdjacent(generation));
    });
  }

  Future<void> _prewarmAdjacent(int generation) async {
    final settings = _ref.read(settingsProvider);
    final probe = await _probe();
    if (_disposed || generation != _previewGeneration) return;
    final candidates = <SeriesCardDto?>[state.nextDrama, state.previousDrama];
    // One batch wave covers both adjacent dramas' first episodes, so the
    // vendor model endpoint is asked once instead of once per drama.
    final videoIds = candidates
        .map((candidate) => candidate?.firstEpisodeId)
        .whereType<String>()
        .where((videoId) => videoId.isNotEmpty)
        .toList();
    if (videoIds.isEmpty) return;
    try {
      await _bridge.preloadStreamsProxy(
        videoIds: videoIds,
        maxQuality: settings.defaultQuality,
        supportsHevc: effectiveSupportsHevc(
          probe: probe,
          backend: settings.playerBackend,
          decodeMode: settings.decodeMode,
        ),
        maxHeight: previewMaxHeight,
      );
    } catch (_) {
      // Warming is speculative; failures must stay invisible.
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
        supportsHevc: effectiveSupportsHevc(
          probe: probe,
          backend: settings.playerBackend,
          decodeMode: settings.decodeMode,
        ),
        maxHeight: previewMaxHeight,
      );
    } catch (_) {
      stream = null;
    }
    if (_disposed || generation != _previewGeneration) {
      if (stream != null) unawaited(_stopStream(stream.token));
      return;
    }

    final previous = _activeStream;
    _activeStream = stream == null
        ? null
        : (token: stream.token, url: stream.localUrl);
    if (previous != null) unawaited(_stopStream(previous.token));
    _publish(state.copyWith(hasPreview: stream != null, previewOpened: false));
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

  Future<void> _stopStream(String token) async {
    try {
      await _bridge.stopStreamProxy(token: token);
    } catch (_) {
      // A dead proxy token is not worth surfacing.
    }
  }

  void _onSnapshot(PlayerSnapshot snapshot) {
    if (_disposed) return;
    _publish(state.copyWith(playerState: snapshot.state));
    // The preview never persists progress; completion only chains the next
    // episode so the hero card keeps playing.
    if (snapshot.state == PlayerLifecycle.completed) {
      unawaited(_handleCompleted());
    }
  }

  Future<void> _handleCompleted() async {
    final card = state.current;
    if (card == null) return;
    final settings = _ref.read(settingsProvider);
    if (!settings.autoNextEpisode) return;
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
    if (nextEpisode == null) return;
    final probe = await _probe();
    if (_disposed || generation != _previewGeneration) return;
    ActiveStreamDto? stream;
    try {
      stream = await _bridge.startStreamProxy(
        videoId: nextEpisode.id,
        maxQuality: settings.defaultQuality,
        supportsHevc: effectiveSupportsHevc(
          probe: probe,
          backend: settings.playerBackend,
          decodeMode: settings.decodeMode,
        ),
        maxHeight: previewMaxHeight,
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
    if (previous != null) unawaited(_stopStream(previous.token));
    _publish(state.copyWith(previewOpened: true));
    await _player.open(stream.localUrl, autoPlay: true);
  }
}

/// The Home screen's state; created once per screen and detached on dispose.
final homeControllerProvider = StateNotifierProvider<HomeController, HomeState>(
  (Ref ref) => HomeController(ref),
);
