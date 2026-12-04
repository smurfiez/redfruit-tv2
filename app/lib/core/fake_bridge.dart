// SPDX-License-Identifier: GPL-3.0-only
// Deterministic in-memory Bridge for widget tests and offline previews.

import 'bridge.dart';

/// One recorded [Bridge] invocation.
///
/// Values are the arguments the UI actually sent, except credentials, which are
/// always redacted so a failing test can never print a session cookie.
class BridgeCall {
  const BridgeCall(this.method, this.args);

  final String method;
  final Map<String, Object?> args;

  @override
  String toString() => '$method($args)';
}

/// A [Bridge] that answers from deterministic in-memory fixtures.
///
/// It is meant for widget tests (Phases 3–4), so it offers:
///  * call recording — [calls], [callsTo], [wasCalled], [callCount], [reset];
///  * controllable latency — [delay] for every call, [delays] per method;
///  * controllable failures — [failWith] for one method, [failAll];
///  * replaceable answers — [respond] for one method;
///  * scripted state — QR polling states, phone-input queue, favourites,
///    reservations, cloud history and stream tokens.
class FakeBridge implements Bridge {
  FakeBridge({
    List<SeriesCardDto>? catalog,
    Map<String, List<EpisodeRefDto>>? episodes,
    List<DanmakuDto>? danmaku,
    List<CommentDto>? commentFixtures,
    List<String>? suggestions,
    Map<String, RankSelectorDto>? rankSelectors,
    List<DiscoverFilterGroupDto>? discoverFilterGroups,
    List<String> qrStates = const <String>['pending', 'scanned', 'authorized'],
    List<PhoneInputPollDto?> phoneInputQueue = const <PhoneInputPollDto?>[],
    this.delay = Duration.zero,
    this.deviceId = 'fake-device',
    this.cacheBytes = 0,
    this.coverCacheBytes = 0,
  })  : catalog = catalog ?? defaultCatalog(),
        episodes = episodes ?? defaultEpisodes(),
        danmaku = danmaku ?? defaultDanmaku(),
        commentFixtures = commentFixtures ?? defaultComments(),
        suggestions = suggestions ?? defaultSuggestions(),
        rankSelectors = rankSelectors ?? defaultRankSelectors(),
        discoverFilterGroups =
            discoverFilterGroups ?? defaultDiscoverFilterGroups(),
        qrStates = List<String>.of(qrStates),
        phoneInputQueue = List<PhoneInputPollDto?>.of(phoneInputQueue),
        favorites = <String>{},
        reservations = <String>{},
        history = <CloudProgressDto>[];

  // -------------------------------------------------------------------------
  // Fixtures
  // -------------------------------------------------------------------------

  /// The catalog every list-shaped answer is derived from.
  final List<SeriesCardDto> catalog;

  /// Episodes per series id.
  final Map<String, List<EpisodeRefDto>> episodes;

  final List<DanmakuDto> danmaku;

  /// Comments every `comments` call answers with.
  final List<CommentDto> commentFixtures;

  final List<String> suggestions;

  /// Per-outer-board ranking selector fixtures.
  final Map<String, RankSelectorDto> rankSelectors;

  /// Filter rows returned by [discoverFiltered]. Option ids that match a
  /// [SeriesCardDto] tag (`drama`, `variety`, `revenge`) filter [catalog];
  /// other option ids only shape the UI.
  final List<DiscoverFilterGroupDto> discoverFilterGroups;

  /// One entry per `qrPoll`: `pending`, `scanned`, `authorized`, `expired`…
  final List<String> qrStates;

  /// One entry per `pollPhoneInput`; `null` entries model "nothing typed yet".
  final List<PhoneInputPollDto?> phoneInputQueue;

  // -------------------------------------------------------------------------
  // Knobs
  // -------------------------------------------------------------------------

  /// Latency applied to every call.
  Duration delay;

  /// Per-method latency; wins over [delay].
  final Map<String, Duration> delays = <String, Duration>{};

  /// Intercepted answers by method name; wins over the fixtures.
  final Map<String, Object?> responses = <String, Object?>{};

  /// Failures by method name.
  final Map<String, Object> failures = <String, Object>{};

  /// Make [method] throw [error] (defaults to a [StateError]).
  void failWith(String method, [Object? error]) {
    failures[method] = error ?? StateError('FakeBridge: $method failed');
  }

  /// Make every method throw [error].
  void failAll([Object? error]) {
    for (final method in _methods) {
      failWith(method, error);
    }
  }

  /// Replace the answer for [method] (must match its declared return type).
  void respond(String method, Object? value) {
    responses[method] = value;
  }

  // -------------------------------------------------------------------------
  // Recorded calls
  // -------------------------------------------------------------------------

  final List<BridgeCall> calls = <BridgeCall>[];

  /// Every recorded call to [method], in order.
  Iterable<BridgeCall> callsTo(String method) =>
      calls.where((BridgeCall call) => call.method == method);

  bool wasCalled(String method) => callsTo(method).isNotEmpty;

  int callCount(String method) => callsTo(method).length;

  /// Clears the call log but keeps fixtures, knobs and scripted state.
  void reset() => calls.clear();

  // -------------------------------------------------------------------------
  // Scripted state
  // -------------------------------------------------------------------------

  final Set<String> favorites;
  final Set<String> reservations;
  final List<CloudProgressDto> history;

  /// Cloud progress most recently uploaded through [uploadCloudProgress].
  CloudProgressDto? uploadedProgress;

  /// Episode count most recently uploaded through [uploadCloudProgress].
  int uploadedEpisodeCount = 0;

  String deviceId;
  int cacheBytes;
  int coverCacheBytes;

  /// Tokens of the streams [startStreamProxy] handed out and that are still live.
  final Map<String, String> activeStreams = <String, String>{};

  /// Video ids warmed through [prewarmStreamProxy].
  final List<String> prewarmedVideoIds = <String>[];

  /// Video ids downloaded through [preloadStreamProxy].
  final List<String> preloadedVideoIds = <String>[];

  /// Video id waves downloaded through [preloadStreamsProxy].
  final List<List<String>> batchPreloadedVideoIds = <List<String>>[];

  /// How many times [cancelStreamPreload] ran.
  int cancelPreloadCount = 0;

  bool phoneInputStopped = false;

  int _streamSeq = 0;
  int _qrSeq = 0;

  @override
  Future<String> ping() =>
      _record('ping', const <String, Object?>{}, () => 'pong');

  @override
  Future<EngineInitDto> init({
    required String cacheDir,
    String? storedDeviceJson,
  }) => _record(
    'init',
    <String, Object?>{'cacheDir': cacheDir, 'storedDeviceJson': storedDeviceJson},
    () => EngineInitDto(
      deviceId: deviceId,
      installId: 'fake-install',
      cacheDir: cacheDir,
    ),
  );

  @override
  Future<CatalogPageDto> homeFeed({required int page, String? cursor}) =>
      _record(
        'home_feed',
        <String, Object?>{'page': page, 'cursor': cursor},
        () => CatalogPageDto(
          items: List<SeriesCardDto>.of(catalog),
          page: page,
          hasMore: false,
        ),
      );

  @override
  Future<List<CategoryTabDto>> discoverCategories() => _record(
    'discover_categories',
    const <String, Object?>{},
    () => <CategoryTabDto>[
      CategoryTabDto(
        id: 'cat-hot',
        label: 'Hot',
        topics: <TopicChipDto>[
          const TopicChipDto(id: 'topic-revenge', label: 'Revenge'),
          const TopicChipDto(id: 'topic-sweet', label: 'Sweet'),
        ],
      ),
      const CategoryTabDto(
        id: 'cat-new',
        label: 'New',
        topics: <TopicChipDto>[],
      ),
    ],
  );

  @override
  Future<CatalogPageDto> discoverFeed({
    required String categoryId,
    String? topicId,
    required int page,
    String? cursor,
  }) => _record(
    'discover_feed',
    <String, Object?>{
      'categoryId': categoryId,
      'topicId': topicId,
      'page': page,
      'cursor': cursor,
    },
    () => CatalogPageDto(
      items: List<SeriesCardDto>.of(catalog),
      page: page,
      hasMore: false,
    ),
  );

  @override
  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  }) => _record(
    'discoverFiltered',
    <String, Object?>{
      'selections': selections,
      'page': page,
      'cursor': cursor,
      'forceRefresh': forceRefresh,
    },
    () {
      final selected = <String, String>{
        for (final DiscoverFilterSelectionDto selection in selections)
          selection.groupType: selection.optionId,
      };
      // Genre and theme rows carry card tags; combining them intersects the
      // catalog. Other rows only shape the UI, mirroring the fake's other
      // non-filtering fixtures.
      const tagTypes = <String>{'genre', 'category_dim_theme'};
      final tagIds = <String>[];
      selected.forEach((String type, String optionId) {
        if (tagTypes.contains(type)) tagIds.add(optionId);
      });
      final seen = <String>{};
      final items = <SeriesCardDto>[];
      for (final card in catalog) {
        if (!seen.add(card.id)) continue;
        if (tagIds.every((String tag) => card.tags.contains(tag))) {
          items.add(card);
        }
      }
      return DiscoverFilteredPageDto(
        items: items,
        groups: discoverFilterGroups,
        page: page,
        hasMore: false,
      );
    },
  );

  @override
  Future<CatalogPageDto> search({required String query, required int page}) =>
      _record(
        'search',
        <String, Object?>{'query': query, 'page': page},
        () {
          final needle = query.trim().toLowerCase();
          return CatalogPageDto(
            items: catalog
                .where(
                  (SeriesCardDto card) =>
                      needle.isEmpty ||
                      card.title.toLowerCase().contains(needle),
                )
                .toList(growable: false),
            page: page,
            hasMore: false,
          );
        },
      );

  @override
  Future<List<String>> suggest({required String query}) => _record(
    'suggest',
    <String, Object?>{'query': query},
    () {
      final needle = query.trim().toLowerCase();
      return suggestions
          .where(
            (String term) =>
                needle.isEmpty || term.toLowerCase().contains(needle),
          )
          .toList(growable: false);
    },
  );

  @override
  Future<RankSelectorDto> rankingBoards({required String outer}) => _record(
    'ranking_boards',
    <String, Object?>{'outer': outer},
    () =>
        rankSelectors[outer] ??
        rankSelectors['all'] ??
        const RankSelectorDto(
          outerSelectedId: '',
          outer: <RankBoardDto>[],
          inner: <RankBoardDto>[],
        ),
  );

  @override
  Future<CatalogPageDto> ranking({
    required String board,
    String? subBoard,
    required int page,
  }) => _record(
    'ranking',
    <String, Object?>{'board': board, 'subBoard': subBoard, 'page': page},
    () => CatalogPageDto(
      items: List<SeriesCardDto>.of(catalog),
      page: page,
      hasMore: false,
    ),
  );

  @override
  Future<SeriesDetailDto> seriesDetail({required String seriesId}) => _record(
    'series_detail',
    <String, Object?>{'seriesId': seriesId},
    () {
      final card = _cardFor(seriesId);
      return SeriesDetailDto(
        id: card.id,
        title: card.title,
        coverUrl: card.coverUrl,
        description: '${card.title} description',
        tags: card.tags,
        statusLabel: 'Completed',
        totalEpisodes: _episodesFor(seriesId).length,
        producer: const ProducerInfoDto(id: 'producer-1', name: 'Fake Studio'),
        upcoming: card.upcoming,
        episodes: _episodesFor(seriesId),
      );
    },
  );

  @override
  Future<List<RelatedWorkDto>> relatedWorks({required String seriesId}) =>
      _record(
        'related_works',
        <String, Object?>{'seriesId': seriesId},
        () => catalog
            .where((SeriesCardDto card) => card.id != seriesId)
            .toList(growable: false)
            .asMap()
            .entries
            .map(
              (MapEntry<int, SeriesCardDto> entry) => RelatedWorkDto(
                series: entry.value,
                seasonNumber: entry.key + 2,
                upcoming: entry.value.upcoming,
              ),
            )
            .toList(growable: false),
      );

  @override
  Future<CatalogPageDto> producerWorks({
    required String producerId,
    required String producerName,
    required int page,
  }) => _record(
    'producer_works',
    <String, Object?>{
      'producerId': producerId,
      'producerName': producerName,
      'page': page,
    },
    () => CatalogPageDto(
      items: List<SeriesCardDto>.of(catalog),
      page: page,
      hasMore: false,
    ),
  );

  @override
  Future<StreamLadderDto> resolveStream({
    required String videoId,
    required bool supportsHevc,
    required int maxHeight,
    required bool speculative,
  }) => _record(
    'resolve_stream',
    <String, Object?>{
      'videoId': videoId,
      'supportsHevc': supportsHevc,
      'maxHeight': maxHeight,
      'speculative': speculative,
    },
    () => StreamLadderDto(
      renditions: <StreamRenditionDto>[
        StreamRenditionDto(
          url: 'https://cdn.test/$videoId-1080.mp4',
          quality: '1080p',
          key: '00ff',
        ),
        StreamRenditionDto(
          url: 'https://cdn.test/$videoId-720.mp4',
          quality: '720p',
          key: '00ff',
        ),
      ],
      selectedIndex: maxHeight >= 1080 ? 0 : 1,
    ),
  );

  @override
  Future<ActiveStreamDto> startStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  }) => _record(
    'start_stream_proxy',
    <String, Object?>{
      'videoId': videoId,
      'maxQuality': maxQuality,
      'supportsHevc': supportsHevc,
      'maxHeight': maxHeight,
    },
    () {
      final token = 'fake-stream-${++_streamSeq}';
      activeStreams[token] = videoId;
      return ActiveStreamDto(
        token: token,
        localUrl: 'http://127.0.0.1:9/stream/$token',
        quality: '${maxQuality}p',
      );
    },
  );

  @override
  Future<void> prewarmStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  }) => _record(
    'prewarm_stream_proxy',
    <String, Object?>{
      'videoId': videoId,
      'maxQuality': maxQuality,
      'supportsHevc': supportsHevc,
      'maxHeight': maxHeight,
    },
    () {
      prewarmedVideoIds.add(videoId);
    },
  );

  @override
  Future<void> preloadStreamProxy({
    required String videoId,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  }) => _record(
    'preload_stream_proxy',
    <String, Object?>{
      'videoId': videoId,
      'maxQuality': maxQuality,
      'supportsHevc': supportsHevc,
      'maxHeight': maxHeight,
    },
    () {
      preloadedVideoIds.add(videoId);
    },
  );

  @override
  Future<void> preloadStreamsProxy({
    required List<String> videoIds,
    required int maxQuality,
    required bool supportsHevc,
    required int maxHeight,
  }) => _record(
    'preload_streams_proxy',
    <String, Object?>{
      'videoIds': videoIds,
      'maxQuality': maxQuality,
      'supportsHevc': supportsHevc,
      'maxHeight': maxHeight,
    },
    () {
      batchPreloadedVideoIds.add(List<String>.of(videoIds));
      preloadedVideoIds.addAll(videoIds);
    },
  );

  @override
  Future<void> cancelStreamPreload() => _record(
    'cancel_stream_preload',
    const <String, Object?>{},
    () {
      cancelPreloadCount += 1;
    },
  );

  @override
  Future<void> stopStreamProxy({required String token}) => _record(
    'stop_stream_proxy',
    <String, Object?>{'token': token},
    () {
      activeStreams.remove(token);
    },
  );

  @override
  Future<String> imageProxyUrl({required String rawHttpsUrl}) => _record(
    'image_proxy_url',
    <String, Object?>{'rawHttpsUrl': rawHttpsUrl},
    () => 'http://127.0.0.1:9/img?u=${Uri.encodeComponent(rawHttpsUrl)}',
  );

  @override
  Future<PhoneInputSessionDto> startPhoneInput({required String lanIpv4}) =>
      _record(
        'start_phone_input',
        <String, Object?>{'lanIpv4': lanIpv4},
        () {
          phoneInputStopped = false;
          return PhoneInputSessionDto(
            token: 'fake-phone',
            url: 'http://$lanIpv4:9/phone',
          );
        },
      );

  @override
  Future<PhoneInputPollDto?> pollPhoneInput({required String token}) => _record(
    'poll_phone_input',
    <String, Object?>{'token': token},
    () {
      if (phoneInputStopped || phoneInputQueue.isEmpty) return null;
      return phoneInputQueue.removeAt(0);
    },
  );

  @override
  Future<bool> publishPhoneResults({
    required String token,
    required int seq,
    required List<PhoneResultItemDto> items,
    String? error,
  }) => _record(
    'publish_phone_results',
    <String, Object?>{
      'token': token,
      'seq': seq,
      'items': items,
      'error': error,
    },
    () => true,
  );

  @override
  Future<void> stopPhoneInput() => _record(
    'stop_phone_input',
    const <String, Object?>{},
    () {
      phoneInputStopped = true;
      phoneInputQueue.clear();
    },
  );

  @override
  Future<CommentPageDto> comments({
    required String seriesId,
    required String episodeId,
    String? cursor,
  }) => _record(
    'comments',
    <String, Object?>{
      'seriesId': seriesId,
      'episodeId': episodeId,
      'cursor': cursor,
    },
    () => CommentPageDto(
      comments: List<CommentDto>.of(commentFixtures),
      atEnd: true,
    ),
  );

  @override
  Future<DanmakuWindowDto> timedDanmaku({
    required String seriesId,
    required String episodeId,
    required int startMs,
    required int durationMs,
    String? cursor,
  }) => _record(
    'timed_danmaku',
    <String, Object?>{
      'seriesId': seriesId,
      'episodeId': episodeId,
      'startMs': startMs,
      'durationMs': durationMs,
      'cursor': cursor,
    },
    () => DanmakuWindowDto(
      items: danmaku
          .where(
            (DanmakuDto item) =>
                item.atMs >= startMs && item.atMs < startMs + durationMs,
          )
          .toList(growable: false),
      atEnd: true,
    ),
  );

  @override
  Future<QrSessionDto> qrBegin() => _record(
    'qr_begin',
    const <String, Object?>{},
    () {
      _qrSeq = 0;
      return const QrSessionDto(
        sessionToken: 'fake-session',
        qrUrl: 'https://qr.test/fake-session',
        appAuthUrl: 'snssdk1128://auth?token=fake-session',
        expiresAtMs: 4102444800000,
      );
    },
  );

  @override
  Future<QrStatusDto> qrPoll({required String sessionToken}) => _record(
    'qr_poll',
    <String, Object?>{'sessionToken': sessionToken},
    () {
      if (qrStates.isEmpty) {
        return QrStatusDto(state: 'pending');
      }
      final index = _qrSeq < qrStates.length ? _qrSeq : qrStates.length - 1;
      _qrSeq++;
      final state = qrStates[index];
      return QrStatusDto(
        state: state,
        credentialsJson: state == 'authorized'
            ? 'cookie=fake-session'
            : null,
      );
    },
  );

  @override
  Future<AccountProfileDto> accountProfile({
    required String credentialsJson,
  }) => _record(
    'account_profile',
    <String, Object?>{'credentialsJson': credentialsJson},
    () => AccountProfileDto(
      userId: 'fake-user',
      name: 'Fake Viewer',
      avatarUrl: 'https://cdn.test/avatar.png',
    ),
  );

  @override
  Future<List<SeriesCardDto>> cloudFavorites({
    required String credentialsJson,
  }) => _record(
    'cloud_favorites',
    <String, Object?>{'credentialsJson': credentialsJson},
    () => catalog
        .where((SeriesCardDto card) => favorites.contains(card.id))
        .toList(growable: false),
  );

  @override
  Future<List<CloudProgressDto>> cloudHistory({
    required String credentialsJson,
  }) => _record(
    'cloud_history',
    <String, Object?>{'credentialsJson': credentialsJson},
    () => List<CloudProgressDto>.of(history),
  );

  @override
  Future<List<SeriesCardDto>> cloudReservations({
    required String credentialsJson,
    required bool online,
  }) => _record(
    'cloud_reservations',
    <String, Object?>{'credentialsJson': credentialsJson, 'online': online},
    () => catalog
        .where((SeriesCardDto card) => reservations.contains(card.id))
        .toList(growable: false),
  );

  @override
  Future<void> setCloudFavorite({
    required String credentialsJson,
    required String seriesId,
    required bool add,
  }) => _record(
    'set_cloud_favorite',
    <String, Object?>{
      'credentialsJson': credentialsJson,
      'seriesId': seriesId,
      'add': add,
    },
    () {
      if (add) {
        favorites.add(seriesId);
      } else {
        favorites.remove(seriesId);
      }
    },
  );

  @override
  Future<void> reserveUpcoming({
    required String credentialsJson,
    required String seriesId,
  }) => _record(
    'reserve_upcoming',
    <String, Object?>{'credentialsJson': credentialsJson, 'seriesId': seriesId},
    () {
      reservations.add(seriesId);
    },
  );

  @override
  Future<void> uploadCloudProgress({
    required String credentialsJson,
    required CloudProgressDto progress,
    required int episodeCount,
  }) => _record(
    'upload_cloud_progress',
    <String, Object?>{
      'credentialsJson': credentialsJson,
      'progress': progress,
      'episodeCount': episodeCount,
    },
    () {
      uploadedProgress = progress;
      uploadedEpisodeCount = episodeCount;
      history
        ..removeWhere(
          (CloudProgressDto row) => row.seriesId == progress.seriesId,
        )
        ..add(progress);
    },
  );

  @override
  Future<String> resetDeviceIdentity() => _record(
    'reset_device_identity',
    const <String, Object?>{},
    () {
      deviceId = '$deviceId-next';
      return deviceId;
    },
  );

  @override
  Future<DiagnosticsDto> diagnosticsSnapshot() => _record(
    'diagnostics_snapshot',
    const <String, Object?>{},
    () => DiagnosticsDto(
      deviceId: deviceId,
      appVersion: '0.1.0-test',
      cacheBytes: cacheBytes,
      coverCacheBytes: coverCacheBytes,
      activeStreams: activeStreams.length,
      preloadEvents: const <String>[],
    ),
  );

  @override
  Future<int> clearImageCache() => _record(
    'clear_image_cache',
    const <String, Object?>{},
    () {
      final cleared = cacheBytes;
      cacheBytes = 0;
      return cleared;
    },
  );

  @override
  Future<int> clearCoverCache() => _record(
    'clearCoverCache',
    const <String, Object?>{},
    () {
      final cleared = coverCacheBytes;
      coverCacheBytes = 0;
      return cleared;
    },
  );

  // -------------------------------------------------------------------------
  // Internals
  // -------------------------------------------------------------------------

  /// Records the call, applies latency and failures, then answers.
  Future<T> _record<T>(
    String method,
    Map<String, Object?> args,
    T Function() fallback,
  ) async {
    calls.add(BridgeCall(method, _redact(args)));
    final wait = delays[method] ?? delay;
    if (wait > Duration.zero) {
      await Future<void>.delayed(wait);
    }
    final failure = failures[method];
    if (failure != null) {
      throw failure;
    }
    if (responses.containsKey(method)) {
      return responses[method] as T;
    }
    return fallback();
  }

  static const Set<String> _credentialKeys = <String>{
    'credentialsJson',
    'credentials_json',
  };

  static Map<String, Object?> _redact(Map<String, Object?> args) {
    if (args.isEmpty) return args;
    var touched = false;
    final safe = <String, Object?>{};
    args.forEach((String key, Object? value) {
      if (_credentialKeys.contains(key) && value != null) {
        safe[key] = '[redacted]';
        touched = true;
      } else {
        safe[key] = value;
      }
    });
    return touched ? safe : args;
  }

  SeriesCardDto _cardFor(String seriesId) {
    for (final card in catalog) {
      if (card.id == seriesId) return card;
    }
    return SeriesCardDto(
      id: seriesId,
      title: 'Series $seriesId',
      coverUrl: 'https://cdn.test/$seriesId.jpg',
      badge: '',
      tags: const <String>[],
      episodeCount: 1,
      firstEpisodeId: '$seriesId-e1',
      upcoming: false,
    );
  }

  List<EpisodeRefDto> _episodesFor(String seriesId) {
    final scripted = episodes[seriesId];
    if (scripted != null) return List<EpisodeRefDto>.of(scripted);
    return <EpisodeRefDto>[
      EpisodeRefDto(
        id: '$seriesId-e1',
        number: 1,
        title: 'Episode 1',
        durationMs: 60000,
      ),
    ];
  }

  /// Every method name the fake can intercept.
  static const List<String> _methods = <String>[
    'ping',
    'init',
    'home_feed',
    'discover_categories',
    'discover_feed',
    'discoverFiltered',
    'search',
    'suggest',
    'ranking_boards',
    'ranking',
    'series_detail',
    'related_works',
    'producer_works',
    'resolve_stream',
    'start_stream_proxy',
    'prewarm_stream_proxy',
    'preload_stream_proxy',
    'cancel_stream_preload',
    'stop_stream_proxy',
    'image_proxy_url',
    'start_phone_input',
    'poll_phone_input',
    'publish_phone_results',
    'stop_phone_input',
    'comments',
    'timed_danmaku',
    'qr_begin',
    'qr_poll',
    'account_profile',
    'cloud_favorites',
    'cloud_history',
    'cloud_reservations',
    'set_cloud_favorite',
    'reserve_upcoming',
    'upload_cloud_progress',
    'reset_device_identity',
    'diagnostics_snapshot',
    'clear_image_cache',
    'clearCoverCache',
  ];

  // -------------------------------------------------------------------------
  // Default fixtures
  // -------------------------------------------------------------------------

  /// Three deterministic series used by every catalog-shaped answer.
  static List<SeriesCardDto> defaultCatalog() => <SeriesCardDto>[
    const SeriesCardDto(
      id: 's1',
      title: 'Fake Drama One',
      coverUrl: 'https://cdn.test/s1.jpg',
      badge: 'Hot',
      tags: <String>['drama', 'revenge'],
      episodeCount: 2,
      firstEpisodeId: 's1-e1',
      score: '9.1',
      synopsis: 'The first fake drama.',
      upcoming: false,
    ),
    const SeriesCardDto(
      id: 's2',
      title: 'Fake Drama Two',
      coverUrl: 'https://cdn.test/s2.jpg',
      badge: 'New',
      tags: <String>['drama'],
      episodeCount: 1,
      firstEpisodeId: 's2-e1',
      upcoming: false,
    ),
    const SeriesCardDto(
      id: 's3',
      title: 'Fake Variety Three',
      coverUrl: 'https://cdn.test/s3.jpg',
      badge: 'Soon',
      tags: <String>['variety'],
      episodeCount: 3,
      firstEpisodeId: 's3-e1',
      upcoming: true,
    ),
  ];

  /// Five upstream-style filter rows. Only `drama`, `variety` and `revenge`
  /// exist as tags in [defaultCatalog], so those are the ids that actually
  /// narrow [discoverFiltered]'s result; the rest keep the UI realistic.
  static List<DiscoverFilterGroupDto> defaultDiscoverFilterGroups() =>
      const <DiscoverFilterGroupDto>[
        DiscoverFilterGroupDto(
          groupType: 'genre',
          label: '类型',
          options: <DiscoverFilterOptionDto>[
            DiscoverFilterOptionDto(id: 'drama', label: '短剧'),
            DiscoverFilterOptionDto(id: 'variety', label: '综艺'),
            DiscoverFilterOptionDto(id: 'comic_series', label: '漫剧'),
            DiscoverFilterOptionDto(id: 'ai_series', label: 'AI 剧'),
          ],
        ),
        DiscoverFilterGroupDto(
          groupType: 'category_dim_theme',
          label: '主题',
          options: <DiscoverFilterOptionDto>[
            DiscoverFilterOptionDto(id: 'revenge', label: '复仇'),
            DiscoverFilterOptionDto(id: 'sweet', label: '甜宠'),
          ],
        ),
        DiscoverFilterGroupDto(
          groupType: 'sort',
          label: '推荐',
          options: <DiscoverFilterOptionDto>[
            DiscoverFilterOptionDto(id: 'default', label: '默认'),
            DiscoverFilterOptionDto(id: 'hot', label: '热门'),
          ],
        ),
        DiscoverFilterGroupDto(
          groupType: 'gender',
          label: '受众',
          options: <DiscoverFilterOptionDto>[
            DiscoverFilterOptionDto(id: 'female', label: '女性'),
            DiscoverFilterOptionDto(id: 'male', label: '男性'),
          ],
        ),
        DiscoverFilterGroupDto(
          groupType: 'creation_status',
          label: '状态',
          options: <DiscoverFilterOptionDto>[
            DiscoverFilterOptionDto(id: 'ongoing', label: '连载'),
            DiscoverFilterOptionDto(id: 'completed', label: '完结'),
          ],
        ),
      ];

  /// Episode lists that match [defaultCatalog].
  static Map<String, List<EpisodeRefDto>> defaultEpisodes() =>
      <String, List<EpisodeRefDto>>{
        's1': <EpisodeRefDto>[
          const EpisodeRefDto(
            id: 's1-e1',
            number: 1,
            title: 'Episode 1',
            durationMs: 60000,
          ),
          const EpisodeRefDto(
            id: 's1-e2',
            number: 2,
            title: 'Episode 2',
            durationMs: 60000,
          ),
        ],
        's2': <EpisodeRefDto>[
          const EpisodeRefDto(
            id: 's2-e1',
            number: 1,
            title: 'Episode 1',
            durationMs: 60000,
          ),
        ],
        's3': <EpisodeRefDto>[
          const EpisodeRefDto(
            id: 's3-e1',
            number: 1,
            title: 'Episode 1',
            durationMs: 60000,
          ),
          const EpisodeRefDto(
            id: 's3-e2',
            number: 2,
            title: 'Episode 2',
            durationMs: 60000,
          ),
          const EpisodeRefDto(
            id: 's3-e3',
            number: 3,
            title: 'Episode 3',
            durationMs: 60000,
          ),
        ],
      };

  /// Danmaku at fixed offsets so windowed fetches are reproducible.
  static List<DanmakuDto> defaultDanmaku() => const <DanmakuDto>[
    DanmakuDto(id: 'd1', text: 'first', atMs: 1000, color: '#ffffff'),
    DanmakuDto(id: 'd2', text: 'second', atMs: 4000, color: '#00ff00'),
    DanmakuDto(id: 'd3', text: 'third', atMs: 9000, color: '#ff0000'),
  ];

  /// Two comments so list rendering has a stable shape.
  static List<CommentDto> defaultComments() => const <CommentDto>[
    CommentDto(
      id: 'c1',
      userName: 'Fan One',
      text: 'great',
      likes: 3,
      createdAtMs: 1700000000000,
    ),
    CommentDto(
      id: 'c2',
      userName: 'Fan Two',
      text: 'again',
      likes: 1,
      createdAtMs: 1700000001000,
    ),
  ];

  /// Search-suggestion fixtures.
  static List<String> defaultSuggestions() => const <String>[
    'fake drama',
    'fake variety',
  ];

  /// Default two-level ranking selector fixtures matching live server ids.
  static Map<String, RankSelectorDto> defaultRankSelectors() {
    List<RankBoardDto> outerFor(String selectedId) => <RankBoardDto>[
      RankBoardDto(id: 'all', label: '全部', selected: selectedId == 'all'),
      RankBoardDto(
        id: 'human',
        label: '真人剧',
        selected: selectedId == 'human',
      ),
      RankBoardDto(
        id: 'comic_series_rank',
        label: '漫剧',
        selected: selectedId == 'comic_series_rank',
      ),
      RankBoardDto(
        id: 'ai_playlet',
        label: 'AI剧',
        selected: selectedId == 'ai_playlet',
      ),
    ];

    return <String, RankSelectorDto>{
      'all': RankSelectorDto(
        outerSelectedId: 'all',
        outer: outerFor('all'),
        inner: const <RankBoardDto>[
          RankBoardDto(id: 'ranklist_hot_sc', label: '推荐榜', selected: true),
          RankBoardDto(
            id: 'ranklist_hot_play_sc',
            label: '热播榜',
            selected: false,
          ),
          RankBoardDto(
            id: 'ranklist_new_rank_sc',
            label: '新剧榜',
            selected: false,
          ),
        ],
      ),
      'human': RankSelectorDto(
        outerSelectedId: 'human',
        outer: outerFor('human'),
        inner: const <RankBoardDto>[
          RankBoardDto(id: 'human_hot_sc', label: '推荐榜', selected: true),
          RankBoardDto(id: 'human_hot_play', label: '热播榜', selected: false),
        ],
      ),
      'comic_series_rank': RankSelectorDto(
        outerSelectedId: 'comic_series_rank',
        outer: outerFor('comic_series_rank'),
        inner: const <RankBoardDto>[
          RankBoardDto(
            id: 'comic_series_hot_sc',
            label: '漫剧推荐榜',
            selected: true,
          ),
          RankBoardDto(
            id: 'comic_series_hot_play',
            label: '漫剧热播榜',
            selected: false,
          ),
        ],
      ),
      'ai_playlet': RankSelectorDto(
        outerSelectedId: 'ai_playlet',
        outer: outerFor('ai_playlet'),
        inner: const <RankBoardDto>[
          RankBoardDto(id: 'ai_hot_sc', label: 'AI推荐榜', selected: true),
        ],
      ),
    };
  }
}
