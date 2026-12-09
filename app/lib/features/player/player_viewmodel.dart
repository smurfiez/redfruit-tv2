// SPDX-License-Identifier: GPL-3.0-only
// Fullscreen player orchestration: proxy startup, HUD layers, recovery and
// auto-next.
//
// Playback / recovery behaviour ports `hongguoTV` (`commit 101dc55`)
// `kotlin-tv/app/src/main/java/com/hongguo/tv/ui/player/TvPlayerActivity.kt`
// (stream ladder retry, dropped-frame downgrade, sleep timer, auto-next).

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/bridge.dart';
import '../../core/codec_probe.dart';
import '../../core/rf_log.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/player/player_controller.dart';
import '../../core/player/switchable_player_controller.dart';
import '../../data/database.dart';
import '../../data/settings_store.dart' as store;

/// Which right-edge drawer pane is open.
enum PlayerDrawerTab { comments, danmaku, settings, related }

/// Sleep-timer choices offered by the drawer.
enum SleepTimerOption { off, minutes15, minutes30, minutes60, endOfEpisode }

/// Everything the player screen renders, in one immutable value.
@immutable
class PlayerViewState {
  const PlayerViewState({
    this.seriesId = '',
    this.episodeId = '',
    this.detail,
    this.episodeIndex = 0,
    this.snapshot = const PlayerSnapshot(),
    this.loading = true,
    this.fatalError,
    this.quality = 1080,
    this.qualityLabel = '',
    this.codecLabel = 'HEVC',
    this.speed = 1.0,
    this.rotation = 0,
    this.aspect = AspectMode.fit,
    this.hudVisible = false,
    this.trayOpen = false,
    this.drawerTab,
    this.seekBadgeForward,
    this.sleepTimer = SleepTimerOption.off,
    this.nextSeason,
    this.episodeBannerVisible = false,
    this.favorite = false,
    this.temporarySpeed,
  });

  final String seriesId;
  final String episodeId;
  final SeriesDetailDto? detail;
  final int episodeIndex;
  final PlayerSnapshot snapshot;

  /// `true` until the first stream proxy answers.
  final bool loading;

  /// Set when the stream never became playable; renders the error card.
  final String? fatalError;

  /// Requested rendition ceiling (`0` = auto, else 480 / 720 / 1080).
  final int quality;

  /// What the proxy actually handed out, e.g. `1080p`.
  final String qualityLabel;
  final String codecLabel;
  final double speed;
  final int rotation;
  final AspectMode aspect;
  final bool hudVisible;
  final bool trayOpen;
  final PlayerDrawerTab? drawerTab;

  /// `null` = no badge; `true` = forward 10 s, `false` = replay 10 s.
  final bool? seekBadgeForward;

  final SleepTimerOption sleepTimer;

  /// Next season that exists but is not playable yet.
  final RelatedWorkDto? nextSeason;

  /// Brief top pill shown after switching episodes with the HUD away.
  final bool episodeBannerVisible;

  /// Whether the current series is in the user's favourites (local or cloud).
  final bool favorite;

  /// Long-press 2× boost rate; `null` means "use the persisted [speed]".
  ///
  /// Never written back to settings — a boost is transient by design.
  final double? temporarySpeed;

  /// The rate the player is actually running at.
  double get effectiveSpeed => temporarySpeed ?? speed;

  List<EpisodeRefDto> get episodes =>
      detail?.episodes ?? const <EpisodeRefDto>[];

  EpisodeRefDto? get episode {
    final list = episodes;
    if (list.isEmpty) return null;
    return list[episodeIndex.clamp(0, list.length - 1)];
  }

  int get totalEpisodes => detail?.totalEpisodes ?? episodes.length;

  int get episodeNumber => episode?.number ?? episodeIndex + 1;

  String get title => detail?.title ?? '';

  String get coverUrl => detail?.coverUrl ?? '';

  bool get playing => snapshot.state == PlayerLifecycle.playing;

  bool get hasError =>
      fatalError != null || snapshot.state == PlayerLifecycle.error;

  String? get errorMessage => fatalError ?? snapshot.errorMessage;

  /// The hairline is only ever drawn over live playback with the HUD away.
  bool get showsProgressStrip => !hudVisible && !hasError && snapshot.isActive;

  PlayerViewState copyWith({
    String? seriesId,
    String? episodeId,
    SeriesDetailDto? detail,
    int? episodeIndex,
    PlayerSnapshot? snapshot,
    bool? loading,
    String? fatalError,
    bool clearFatalError = false,
    int? quality,
    String? qualityLabel,
    String? codecLabel,
    double? speed,
    int? rotation,
    AspectMode? aspect,
    bool? hudVisible,
    bool? trayOpen,
    PlayerDrawerTab? drawerTab,
    bool clearDrawer = false,
    bool? seekBadgeForward,
    bool clearSeekBadge = false,
    SleepTimerOption? sleepTimer,
    RelatedWorkDto? nextSeason,
    bool clearNextSeason = false,
    bool? episodeBannerVisible,
    bool? favorite,
    double? temporarySpeed,
    bool clearTemporarySpeed = false,
  }) {
    return PlayerViewState(
      seriesId: seriesId ?? this.seriesId,
      episodeId: episodeId ?? this.episodeId,
      detail: detail ?? this.detail,
      episodeIndex: episodeIndex ?? this.episodeIndex,
      snapshot: snapshot ?? this.snapshot,
      loading: loading ?? this.loading,
      fatalError: clearFatalError ? null : (fatalError ?? this.fatalError),
      quality: quality ?? this.quality,
      qualityLabel: qualityLabel ?? this.qualityLabel,
      codecLabel: codecLabel ?? this.codecLabel,
      speed: speed ?? this.speed,
      rotation: rotation ?? this.rotation,
      aspect: aspect ?? this.aspect,
      hudVisible: hudVisible ?? this.hudVisible,
      trayOpen: trayOpen ?? this.trayOpen,
      drawerTab: clearDrawer ? null : (drawerTab ?? this.drawerTab),
      seekBadgeForward: clearSeekBadge
          ? null
          : (seekBadgeForward ?? this.seekBadgeForward),
      sleepTimer: sleepTimer ?? this.sleepTimer,
      nextSeason: clearNextSeason ? null : (nextSeason ?? this.nextSeason),
      episodeBannerVisible: episodeBannerVisible ?? this.episodeBannerVisible,
      favorite: favorite ?? this.favorite,
      temporarySpeed: clearTemporarySpeed
          ? null
          : (temporarySpeed ?? this.temporarySpeed),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlayerViewState &&
        other.seriesId == seriesId &&
        other.episodeId == episodeId &&
        other.detail == detail &&
        other.episodeIndex == episodeIndex &&
        other.snapshot == snapshot &&
        other.loading == loading &&
        other.fatalError == fatalError &&
        other.quality == quality &&
        other.qualityLabel == qualityLabel &&
        other.codecLabel == codecLabel &&
        other.speed == speed &&
        other.rotation == rotation &&
        other.aspect == aspect &&
        other.hudVisible == hudVisible &&
        other.trayOpen == trayOpen &&
        other.drawerTab == drawerTab &&
        other.seekBadgeForward == seekBadgeForward &&
        other.sleepTimer == sleepTimer &&
        other.nextSeason == nextSeason &&
        other.episodeBannerVisible == episodeBannerVisible &&
        other.favorite == favorite &&
        other.temporarySpeed == temporarySpeed;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    seriesId,
    episodeId,
    detail,
    episodeIndex,
    snapshot,
    loading,
    fatalError,
    quality,
    qualityLabel,
    codecLabel,
    speed,
    rotation,
    aspect,
    hudVisible,
    trayOpen,
    drawerTab,
    seekBadgeForward,
    sleepTimer,
    nextSeason,
    episodeBannerVisible,
    favorite,
    temporarySpeed,
  ]);
}

/// The player state machine. Owns nothing it did not create: the
/// [PlayerController], the database and the bridge are injected.
class PlayerViewModel extends ChangeNotifier {
  PlayerViewModel({
    required this.bridge,
    required this.player,
    required this.database,
    required this.codecProbe,
    required this.persistSettings,
    required this.settings,
    required String seriesId,
    required String episodeId,
    this.startAt,
    this.credentialsProvider,
  }) : _seriesId = seriesId,
       _episodeId = episodeId,
       _state = PlayerViewState(
         seriesId: seriesId,
         episodeId: episodeId,
         quality: settings.defaultQuality,
         speed: settings.defaultSpeed,
         rotation: settings.rotationDegrees,
         aspect: _aspectFromSettings(settings.aspectMode),
       );

  /// How long one frame of seek feedback stays on screen.
  static const Duration seekBadgeDuration = Duration(milliseconds: 1200);

  /// The HUD slides away this long after playback resumes.
  static const Duration hudAutoHideDelay = Duration(milliseconds: 300);

  /// The HUD auto-hides after this much D-pad inactivity while playing.
  static const Duration hudInactivityDelay = Duration(seconds: 5);

  /// How long the episode-switch banner stays on screen.
  static const Duration episodeBannerDuration = Duration(seconds: 2);

  /// The next episode is disk-preloaded after this much continuous playback.
  static const Duration prewarmDelay = Duration(seconds: 3);

  static const Duration _progressInterval = Duration(seconds: 5);

  /// Cloud resume points are throttled; the Drift point still writes every 5 s.
  static const Duration _cloudProgressInterval = Duration(seconds: 30);

  /// One rendition step down when decoding starts to struggle.
  static const List<int> qualityLadder = <int>[1080, 720, 480];

  final Bridge bridge;
  final PlayerController player;
  final AppDatabase database;
  final CodecProbe codecProbe;

  /// Persists a settings change made from the drawer.
  final Future<void> Function(
    store.AppSettings Function(store.AppSettings) change,
  )
  persistSettings;

  /// Live settings copy, refreshed by [applySettings] on every change.
  store.AppSettings settings;

  /// User-supplied resume point for the first episode.
  final Duration? startAt;

  /// Signed-in credentials getter; `null` when signed out. Injected by the
  /// screen so this class stays decoupled from Riverpod.
  final String? Function()? credentialsProvider;

  PlayerViewState _state;
  PlayerViewState get state => _state;

  /// High-frequency playback channel: `position`, `buffered`, `fps` and
  /// `droppedFrames` change on every 250 ms backend tick. Thin consumers
  /// (danmaku, scrubber, progress strip) listen here instead of forcing the
  /// whole player route to rebuild via [notifyListeners].
  final ValueNotifier<PlayerSnapshot> playback = ValueNotifier<PlayerSnapshot>(
    const PlayerSnapshot(),
  );

  String _seriesId;
  String _episodeId;

  StreamSubscription<PlayerSnapshot>? _subscription;
  String? _streamToken;
  int _streamGeneration = 0;
  bool _supportsHevc = false;
  bool _disposed = false;
  bool _retried = false;
  bool _prewarmed = false;
  CodecProbeResult? _probeResult;
  bool _completionHandled = false;
  bool _autoPlayIntent = true;
  bool? _wakelockOn;

  Timer? _progressTimer;
  DateTime? _lastCloudUploadAt;
  Timer? _prewarmTimer;
  Timer? _sleepTimer;
  Timer? _seekBadgeTimer;
  Timer? _hudHideTimer;
  Timer? _hudInactivityTimer;
  Timer? _episodeBannerTimer;

  int _frameWindowMs = 0;
  int _frameWindowDropped = 0;

  final LongPressDebouncer _episodeDebouncer = LongPressDebouncer();

  store.AppSettings get _settings => settings;

  /// Mirrors a settings change made elsewhere (drawer, settings screen).
  void applySettings(store.AppSettings next) {
    if (next == settings) return;
    settings = next;
  }

  static AspectMode _aspectFromSettings(store.AspectMode mode) =>
      AspectMode.values.firstWhere(
        (AspectMode value) => value.name == mode.name,
        orElse: () => AspectMode.fit,
      );

  /// Loads the episode list, starts the proxy and opens the stream.
  Future<void> initialize() async {
    _subscription = player.snapshots.listen(_onSnapshot);
    try {
      final detail = await bridge.seriesDetail(seriesId: _seriesId);
      if (_disposed) return;
      var index = detail.episodes.indexWhere(
        (EpisodeRefDto episode) => episode.id == _episodeId,
      );
      if (index < 0) index = 0;
      if (detail.episodes.isNotEmpty) _episodeId = detail.episodes[index].id;
      _state = _state.copyWith(
        detail: detail,
        seriesId: detail.id,
        episodeIndex: index,
        episodeId: _episodeId,
      );
      _notify();
      unawaited(_loadFavorite());
      await _startStream(startAt: startAt ?? Duration.zero, autoPlay: true);
    } catch (error) {
      await _fail(error, retry: false);
    }
  }

  // -------------------------------------------------------------------------
  // Startup and streams
  // -------------------------------------------------------------------------

  /// Cached platform scan so episode switches never re-run the Android
  /// `MediaCodecList` platform-channel probe (mirrors `HomeController._probe`).
  Future<CodecProbeResult> _probe() async {
    final cached = _probeResult;
    if (cached != null) return cached;
    CodecProbeResult result;
    try {
      result = await codecProbe.probe();
    } catch (error) {
      debugPrint('redfruit: codec probe failed — $error');
      result = CodecProbeResult.unavailable;
    }
    _probeResult = result;
    return result;
  }

  Future<void> _startStream({
    required Duration startAt,
    required bool autoPlay,
  }) async {
    final generation = ++_streamGeneration;
    _completionHandled = true;
    _autoPlayIntent = autoPlay;
    final oldToken = _streamToken;
    final probe = await _probe();
    if (_disposed || generation != _streamGeneration) return;
    _supportsHevc = effectiveSupportsHevc(
      probe: probe,
      backend: _settings.playerBackend,
      decodeMode: _settings.decodeMode,
    );
    _state = _state.copyWith(codecLabel: _supportsHevc ? 'HEVC' : 'AVC');
    _notify();
    final startProxyWatch = Stopwatch()..start();
    try {
      final ActiveStreamDto stream = await bridge.startStreamProxy(
        videoId: _episodeId,
        maxQuality: _state.quality,
        supportsHevc: _supportsHevc,
        maxHeight: 1080,
      );
      RfLog.log(
        'startStreamProxy ep=$_episodeId q=${_state.quality} hevc=$_supportsHevc'
        ' took=${startProxyWatch.elapsedMilliseconds}ms',
      );
      if (_disposed || generation != _streamGeneration) {
        await _stopProxy(stream.token);
        return;
      }
      _streamToken = stream.token;
      _state = _state.copyWith(
        qualityLabel: stream.quality,
        loading: false,
        clearFatalError: true,
      );
      _notify();
      final openWatch = Stopwatch()..start();
      await player.open(stream.localUrl, startAt: startAt, autoPlay: autoPlay);
      RfLog.log(
        'player.open ep=$_episodeId took=${openWatch.elapsedMilliseconds}ms',
      );
      if (_disposed || generation != _streamGeneration) return;
      await player.setSpeed(_state.speed);
      if (_disposed || generation != _streamGeneration) return;
      await player.setRotationDegrees(_state.rotation);
      if (_disposed || generation != _streamGeneration) return;
      await player.setAspectMode(_state.aspect);
      if (_disposed || generation != _streamGeneration) return;
      if (autoPlay) {
        await player.play();
        if (_disposed || generation != _streamGeneration) return;
      }
      _completionHandled = false;
    } catch (error) {
      if (!_disposed && generation == _streamGeneration) {
        await _fail(error);
      }
    } finally {
      if (oldToken != null && oldToken != _streamToken) {
        await _stopProxy(oldToken);
      }
    }
  }

  Future<void> _stopProxy(String token) async {
    try {
      await bridge.stopStreamProxy(token: token);
    } catch (error) {
      debugPrint('redfruit: stop_stream_proxy failed — $error');
    }
  }

  /// Switches to [index] in place: fresh proxy token, open at zero.
  Future<void> _loadEpisode(int index) async {
    final list = _state.episodes;
    if (list.isEmpty) return;
    final clamped = index.clamp(0, list.length - 1);
    final episode = list[clamped];
    RfLog.log(
      'loadEpisode $_episodeId -> ${episode.id} (index $clamped,'
      ' q=${_state.quality})',
    );
    _completionHandled = true;
    if (episode.id != _episodeId) {
      final token = _streamToken;
      _streamToken = null;
      // Teardown runs out of band: `SLOT_LIMIT = 2` safely holds both slots
      // during the brief overlap, so the next proxy starts immediately.
      if (token != null) unawaited(_stopProxy(token));
    }
    _episodeId = episode.id;
    _prewarmed = false;
    _retried = false;
    _frameWindowMs = 0;
    _frameWindowDropped = 0;
    _prewarmTimer?.cancel();
    _prewarmTimer = null;
    _state = _state.copyWith(
      episodeId: episode.id,
      episodeIndex: clamped,
      trayOpen: false,
      loading: true,
      clearFatalError: true,
      clearNextSeason: true,
      snapshot: _state.snapshot.copyWith(
        state: PlayerLifecycle.loading,
        position: Duration.zero,
        clearError: true,
      ),
    );
    _notify();
    await _startStream(startAt: Duration.zero, autoPlay: true);
  }

  Future<void> _fail(Object error, {bool retry = true}) async {
    if (_disposed) return;
    if (retry && !_retried) {
      _retried = true;
      _state = _state.copyWith(loading: true);
      _notify();
      await _startStream(
        startAt: _state.snapshot.position,
        autoPlay: _autoPlayIntent,
      );
      return;
    }
    _state = _state.copyWith(loading: false, fatalError: '$error');
    _notify();
    await _setWakelock(false);
  }

  // -------------------------------------------------------------------------
  // Snapshot pipeline and recovery
  // -------------------------------------------------------------------------

  void _onSnapshot(PlayerSnapshot snapshot) {
    if (_disposed) return;
    final previous = _state.snapshot;
    _state = _state.copyWith(snapshot: snapshot);
    // The 4 Hz channel: position / buffered / fps / droppedFrames updates go
    // here and never rebuild the player route.
    playback.value = snapshot;
    // Only stable fields (plus lifecycle) are worth a full route rebuild.
    if (snapshot.state != previous.state ||
        snapshot.duration != previous.duration ||
        snapshot.videoSize != previous.videoSize ||
        snapshot.errorMessage != previous.errorMessage ||
        snapshot.decoderName != previous.decoderName) {
      _notify();
    }
    if (snapshot.state != previous.state) {
      RfLog.log(
        'lifecycle ${previous.state.name} -> ${snapshot.state.name}'
        ' pos=${snapshot.position.inMilliseconds}ms'
        ' buffered=${snapshot.buffered.inMilliseconds}ms',
      );
    }
    unawaited(_setWakelock(snapshot.state == PlayerLifecycle.playing));
    _syncPlaybackTimers(snapshot);
    if (snapshot.state == PlayerLifecycle.playing &&
        previous.state != PlayerLifecycle.playing) {
      bumpHudInactivity();
    }
    if (previous.state == PlayerLifecycle.playing &&
        snapshot.state != PlayerLifecycle.playing) {
      // Inactivity auto-hide only applies to live playback.
      _hudInactivityTimer?.cancel();
      _hudInactivityTimer = null;
    }
    if (snapshot.state == PlayerLifecycle.paused &&
        previous.state == PlayerLifecycle.playing) {
      unawaited(saveProgress(forceCloud: true));
    }
    if (snapshot.state == PlayerLifecycle.error &&
        previous.state != PlayerLifecycle.error) {
      unawaited(_onPlaybackError(snapshot));
    }
    if (snapshot.state == PlayerLifecycle.completed &&
        previous.state != PlayerLifecycle.completed) {
      unawaited(_onCompleted());
    }
    _checkFrameHealth(snapshot, previous);
  }

  void _syncPlaybackTimers(PlayerSnapshot snapshot) {
    final playing = snapshot.state == PlayerLifecycle.playing;
    if (playing) {
      _progressTimer ??= Timer.periodic(
        _progressInterval,
        (Timer _) => unawaited(saveProgress()),
      );
      if (!_prewarmed && _prewarmTimer == null) {
        RfLog.log('prewarm timer armed (${prewarmDelay.inSeconds}s)');
        _prewarmTimer ??= Timer(prewarmDelay, () {
          if (_disposed) return;
          _prewarmed = true;
          RfLog.log('prewarm timer FIRED');
          unawaited(_prewarmNext());
        });
      }
    } else {
      if (_prewarmTimer != null) {
        RfLog.log('prewarm timer CANCELLED (state=${snapshot.state.name})');
      }
      _progressTimer?.cancel();
      _progressTimer = null;
      _prewarmTimer?.cancel();
      _prewarmTimer = null;
    }
  }

  Future<void> _prewarmNext() async {
    if (_disposed) return;
    final list = _state.episodes;
    final next = _state.episodeIndex + 1;
    if (next >= list.length) return;
    // One batch wave covers the next episodes, so the vendor model endpoint
    // is asked once instead of once per episode.
    final end = min(next + 3, list.length);
    final ids = <String>[for (var i = next; i < end; i++) list[i].id];
    RfLog.log('preload fire eps=$ids q=${_state.quality}');
    try {
      await bridge.preloadStreamsProxy(
        videoIds: ids,
        maxQuality: _state.quality,
        supportsHevc: _supportsHevc,
        maxHeight: 1080,
      );
    } catch (error) {
      debugPrint('redfruit: preload_streams_proxy failed — $error');
    }
  }

  /// Stops the in-flight background download while keeping completed files.
  Future<void> _cancelPreload() async {
    RfLog.log('cancelStreamPreload requested');
    try {
      await bridge.cancelStreamPreload();
    } catch (error) {
      debugPrint('redfruit: cancel_stream_preload failed — $error');
    }
  }

  Future<void> _onPlaybackError(PlayerSnapshot snapshot) async {
    final message = (snapshot.errorMessage ?? '').toLowerCase();
    final decoderFailure =
        message.contains('decoder') || message.contains('codec');
    if (decoderFailure && _settings.autoDowngradeQuality && _canDowngrade) {
      await _degrade();
      return;
    }
    if (!_retried) {
      _retried = true;
      _state = _state.copyWith(loading: true);
      _notify();
      await _startStream(startAt: snapshot.position, autoPlay: _autoPlayIntent);
      return;
    }
    if (_settings.autoDowngradeQuality && _canDowngrade) {
      await _degrade();
      return;
    }
    _state = _state.copyWith(
      loading: false,
      fatalError: snapshot.errorMessage ?? snapshot.state.name,
    );
    _notify();
    await _setWakelock(false);
  }

  bool get _canDowngrade {
    final index = qualityLadder.indexOf(_state.quality);
    return index >= 0 && index + 1 < qualityLadder.length;
  }

  Future<void> _degrade() async {
    if (!_canDowngrade) return;
    final index = qualityLadder.indexOf(_state.quality);
    await switchQuality(qualityLadder[index + 1]);
  }

  /// Steps down when more than a quarter of the expected frames are dropped
  /// over a four-second window (30 fps panel budget).
  void _checkFrameHealth(PlayerSnapshot snapshot, PlayerSnapshot previous) {
    if (!_settings.autoDowngradeQuality) return;
    if (snapshot.state != PlayerLifecycle.playing) {
      _frameWindowMs = 0;
      _frameWindowDropped = 0;
      return;
    }
    final delta = snapshot.position - previous.position;
    if (delta <= Duration.zero) return;
    _frameWindowMs += delta.inMilliseconds;
    final dropped = snapshot.droppedFrames - previous.droppedFrames;
    if (dropped > 0) _frameWindowDropped += dropped;
    if (_frameWindowMs < 4000) return;
    final expected = _frameWindowMs / 1000.0 * 30.0;
    final ratio = expected <= 0 ? 0.0 : _frameWindowDropped / expected;
    _frameWindowMs = 0;
    _frameWindowDropped = 0;
    if (ratio > 0.25 && _canDowngrade) unawaited(_degrade());
  }

  Future<void> _onCompleted() async {
    if (_completionHandled) return;
    _completionHandled = true;
    await saveProgress(forceCloud: true);
    if (_state.sleepTimer == SleepTimerOption.endOfEpisode) {
      await player.pause();
      return;
    }
    if (_settings.autoNextEpisode &&
        _state.episodeIndex + 1 < _state.episodes.length) {
      await _loadEpisode(_state.episodeIndex + 1);
      return;
    }
    if (_settings.crossSeasonAutoPlay) await _advanceToNextSeason();
  }

  Future<void> _advanceToNextSeason() async {
    try {
      final related = await bridge.relatedWorks(seriesId: _seriesId);
      if (_disposed) return;
      final candidates =
          related
              .where(
                (RelatedWorkDto work) =>
                    (work.seasonNumber ?? 0) > 1 &&
                    (work.series.firstEpisodeId ?? '').isNotEmpty,
              )
              .toList(growable: true)
            ..sort(
              (RelatedWorkDto a, RelatedWorkDto b) =>
                  (a.seasonNumber ?? 0).compareTo(b.seasonNumber ?? 0),
            );
      if (candidates.isEmpty) return;
      final next = candidates.first;
      if (next.upcoming || next.series.upcoming) {
        _state = _state.copyWith(nextSeason: next);
        _notify();
        return;
      }
      await _openSeries(next.series.id, next.series.firstEpisodeId!);
    } catch (error) {
      debugPrint('redfruit: cross-season advance failed — $error');
    }
  }

  Future<void> _openSeries(String seriesId, String episodeId) async {
    final detail = await bridge.seriesDetail(seriesId: seriesId);
    if (_disposed) return;
    _seriesId = detail.id;
    _episodeId = episodeId;
    var index = detail.episodes.indexWhere(
      (EpisodeRefDto episode) => episode.id == episodeId,
    );
    if (index < 0) index = 0;
    _state = _state.copyWith(
      detail: detail,
      seriesId: detail.id,
      episodeIndex: index,
      favorite: false,
    );
    _notify();
    unawaited(_loadFavorite());
    await _loadEpisode(index);
  }

  // -------------------------------------------------------------------------
  // Favourites
  // -------------------------------------------------------------------------

  /// Bumped for every local favourite intent so a late cloud answer can never
  /// overwrite a toggle the user just made.
  int _favoriteEpoch = 0;

  /// `true` while a toggle is being persisted; repeated OK presses are ignored
  /// instead of queueing duplicate writes.
  bool _favoriteWriteInFlight = false;

  /// Reads the favourite flag for the current series: Drift first, then the
  /// cloud when this session is signed in.
  Future<void> _loadFavorite() async {
    final seriesId = _seriesId;
    final epoch = _favoriteEpoch;
    // The getter reads Riverpod state and throws once the screen is disposed,
    // so it is read before the first await and inside a guard.
    String? credentials;
    try {
      credentials = credentialsProvider?.call();
    } catch (error) {
      debugPrint('redfruit: favorite credentials unavailable — $error');
    }
    var favorite = false;
    try {
      final rows = await database.favorites();
      favorite = rows.any((LocalFavorite row) => row.seriesId == seriesId);
    } catch (error) {
      debugPrint('redfruit: local favorite lookup failed — $error');
    }
    if (!_isFavoriteAnswerCurrent(seriesId, epoch)) return;
    if (!favorite && credentials != null) {
      try {
        final cloud = await bridge.cloudFavorites(credentialsJson: credentials);
        favorite = cloud.any((SeriesCardDto card) => card.id == seriesId);
      } catch (error) {
        debugPrint('redfruit: cloud favorite lookup failed — $error');
      }
      if (!_isFavoriteAnswerCurrent(seriesId, epoch)) return;
    }
    _state = _state.copyWith(favorite: favorite);
    _notify();
  }

  /// `true` while a favourite answer still describes what the user sees.
  bool _isFavoriteAnswerCurrent(String seriesId, int epoch) =>
      !_disposed && _seriesId == seriesId && _favoriteEpoch == epoch;

  /// Adds/removes the current series locally and, when signed in, in the cloud.
  Future<void> toggleFavorite() async {
    final detail = _state.detail;
    if (_disposed || detail == null || _favoriteWriteInFlight) return;
    _favoriteWriteInFlight = true;
    // A cross-season switch can move the player to another series mid-write;
    // write and publish against the series that was on screen when OK landed.
    final seriesId = _seriesId;
    final epoch = ++_favoriteEpoch;
    bumpHudInactivity();
    final add = !_state.favorite;
    String? credentials;
    try {
      credentials = credentialsProvider?.call();
    } catch (error) {
      debugPrint('redfruit: favorite credentials unavailable — $error');
    }
    try {
      if (credentials != null) {
        await bridge.setCloudFavorite(
          credentialsJson: credentials,
          seriesId: seriesId,
          add: add,
        );
      }
      if (add) {
        await database.addFavorite(
          seriesId: seriesId,
          title: detail.title,
          coverUrl: detail.coverUrl,
          badge: detail.totalEpisodes > 0 ? '全 ${detail.totalEpisodes} 集' : '',
          episodeCount: detail.totalEpisodes,
        );
      } else {
        await database.removeFavorite(seriesId);
      }
      if (!_isFavoriteAnswerCurrent(seriesId, epoch)) return;
      _state = _state.copyWith(favorite: add);
      _notify();
    } catch (error) {
      // Keep the previous state so the HUD never lies about persistence, but
      // re-read: a cloud write may have landed while the Drift write failed.
      debugPrint('redfruit: favorite persistence failed — $error');
      unawaited(_loadFavorite());
    } finally {
      _favoriteWriteInFlight = false;
      bumpHudInactivity();
    }
  }

  // -------------------------------------------------------------------------
  // Remote-key actions
  // -------------------------------------------------------------------------

  /// `OK` over a bare picture: pause and reveal the HUD.
  Future<void> handleActivate() async {
    if (!_state.hudVisible) {
      if (_state.snapshot.state != PlayerLifecycle.paused) await pause();
      showHud();
      return;
    }
    await togglePlayFromHud();
  }

  /// `MENU` toggles the HUD and never changes play/pause.
  void toggleHud() {
    if (_state.hudVisible) {
      hideHud();
    } else {
      showHud();
    }
  }

  void showHud() {
    _hudHideTimer?.cancel();
    _hudHideTimer = null;
    _state = _state.copyWith(hudVisible: true);
    _notify();
    bumpHudInactivity();
  }

  void hideHud() {
    _hudHideTimer?.cancel();
    _hudHideTimer = null;
    _hudInactivityTimer?.cancel();
    _hudInactivityTimer = null;
    _state = _state.copyWith(
      hudVisible: false,
      trayOpen: false,
      clearDrawer: true,
    );
    _notify();
  }

  /// Rearms the 5 s D-pad inactivity timer while the HUD shows over playback.
  void bumpHudInactivity() {
    _hudInactivityTimer?.cancel();
    _hudInactivityTimer = null;
    if (!_state.hudVisible || !_state.playing) return;
    if (_state.trayOpen || _state.drawerTab != null) return;
    _hudInactivityTimer = Timer(hudInactivityDelay, () {
      if (_disposed) return;
      hideHud();
    });
  }

  /// Play/pause from the HUD; resuming also dismisses the HUD 300 ms later.
  Future<void> togglePlayFromHud() async {
    if (_state.snapshot.state == PlayerLifecycle.playing) {
      await pause();
      return;
    }
    await play();
    _hudHideTimer?.cancel();
    _hudHideTimer = Timer(hudAutoHideDelay, () {
      if (_disposed) return;
      hideHud();
    });
  }

  Future<void> play() async {
    _autoPlayIntent = true;
    await player.play();
  }

  Future<void> pause() async {
    _autoPlayIntent = false;
    await player.pause();
    await saveProgress(forceCloud: true);
  }

  Future<void> seekBy(Duration delta) async {
    final snapshot = _state.snapshot;
    var target = snapshot.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (snapshot.duration > Duration.zero && target > snapshot.duration) {
      target = snapshot.duration;
    }
    _seekBadgeTimer?.cancel();
    _seekBadgeTimer = Timer(seekBadgeDuration, () {
      if (_disposed) return;
      _state = _state.copyWith(clearSeekBadge: true);
      _notify();
    });
    _state = _state.copyWith(seekBadgeForward: delta > Duration.zero);
    _notify();
    await player.seek(target);
  }

  /// Scrubber commit: no badge, clamped to the media bounds.
  Future<void> seekTo(Duration position) async {
    final snapshot = _state.snapshot;
    var target = position;
    if (target < Duration.zero) target = Duration.zero;
    if (snapshot.duration > Duration.zero && target > snapshot.duration) {
      target = snapshot.duration;
    }
    await player.seek(target);
  }

  Future<void> replayTen() => seekBy(const Duration(seconds: -10));

  Future<void> forwardTen() => seekBy(const Duration(seconds: 10));

  /// `UP`: previous episode, once per key hold.
  Future<void> previousEpisode() async {
    if (!_episodeDebouncer.tryAcquire()) return;
    if (_state.episodeIndex <= 0) return;
    _flashEpisodeBanner();
    await _loadEpisode(_state.episodeIndex - 1);
  }

  /// `DOWN`: next episode, once per key hold.
  Future<void> nextEpisode() async {
    if (!_episodeDebouncer.tryAcquire()) return;
    if (_state.episodeIndex + 1 >= _state.episodes.length) return;
    _flashEpisodeBanner();
    await _loadEpisode(_state.episodeIndex + 1);
  }

  /// Shows the `Ep n / total` pill for two seconds after a D-pad switch
  /// with the HUD away.
  void _flashEpisodeBanner() {
    if (_state.hudVisible) return;
    _episodeBannerTimer?.cancel();
    _state = _state.copyWith(episodeBannerVisible: true);
    _notify();
    _episodeBannerTimer = Timer(episodeBannerDuration, () {
      if (_disposed) return;
      _episodeBannerTimer = null;
      _state = _state.copyWith(episodeBannerVisible: false);
      _notify();
    });
  }

  Future<void> selectEpisode(int index) => _loadEpisode(index);

  /// `BACK` dismisses exactly one layer; `false` means "leave the player".
  Future<bool> handleBack() async {
    if (_state.trayOpen) {
      toggleTray();
      return true;
    }
    if (_state.drawerTab != null) {
      closeDrawer();
      return true;
    }
    if (_state.hudVisible) {
      hideHud();
      return true;
    }
    return false;
  }

  void toggleTray() {
    final closing = _state.trayOpen;
    _state = _state.copyWith(trayOpen: !closing, clearDrawer: true);
    _notify();
    if (closing) bumpHudInactivity();
  }

  void openDrawer(PlayerDrawerTab tab) {
    _state = _state.copyWith(drawerTab: tab, trayOpen: false);
    _notify();
  }

  void closeDrawer() {
    _state = _state.copyWith(clearDrawer: true);
    _notify();
    bumpHudInactivity();
  }

  // -------------------------------------------------------------------------
  // Drawer actions
  // -------------------------------------------------------------------------

  /// Restarts the proxy on a new rendition, keeping position and play state.
  Future<void> switchQuality(int quality) async {
    if (quality == _state.quality) return;
    final position = _state.snapshot.position;
    final wasPlaying =
        _state.snapshot.state == PlayerLifecycle.playing ||
        _state.snapshot.state == PlayerLifecycle.buffering ||
        _state.snapshot.state == PlayerLifecycle.loading;
    _state = _state.copyWith(
      quality: quality,
      clearFatalError: true,
      loading: true,
    );
    _notify();
    // The next episode must be re-preloaded at the new rendition once playback
    // steadies again; the old download is for the wrong quality now.
    _prewarmed = false;
    _prewarmTimer?.cancel();
    _prewarmTimer = null;
    unawaited(_cancelPreload());
    _retried = true;
    await _startStream(startAt: position, autoPlay: wasPlaying);
  }

  /// Applies a new Android playback backend from the player drawer.
  Future<void> setPlayerBackend(PlayerBackend backend) =>
      _applyPlaybackConfig(backend: backend, decodeMode: _settings.decodeMode);

  /// Applies a new Android decoder path from the player drawer.
  Future<void> setDecodeMode(DecodeMode mode) =>
      _applyPlaybackConfig(backend: _settings.playerBackend, decodeMode: mode);

  /// Persists the backend/decoder choice, switches the live player and, when
  /// the effective HEVC capability flips, renegotiates the proxied stream.
  Future<void> _applyPlaybackConfig({
    required PlayerBackend backend,
    required DecodeMode decodeMode,
  }) async {
    final previous = _settings;
    if (previous.playerBackend == backend &&
        previous.decodeMode == decodeMode) {
      return;
    }
    final oldHevc = _supportsHevc;
    final probe = _probeResult;
    final newHevc = probe == null
        ? oldHevc
        : effectiveSupportsHevc(
            probe: probe,
            backend: backend,
            decodeMode: decodeMode,
          );
    final position = _state.snapshot.position;
    final wasPlaying =
        _state.snapshot.state == PlayerLifecycle.playing ||
        _state.snapshot.state == PlayerLifecycle.buffering ||
        _state.snapshot.state == PlayerLifecycle.loading;
    final bool codecChanged = newHevc != oldHevc && _streamToken != null;

    settings = previous.copyWith(
      playerBackend: backend,
      decodeMode: decodeMode,
    );
    // Configure the live player before persisting settings: SettingsController
    // notifies `ref.listen(settingsProvider)` in `player_factory.dart`
    // synchronously, so configuring first makes that listener's `configure`
    // call an idempotent no-op instead of reopening the stale stream.
    final controller = player;
    if (controller is SwitchablePlayerController) {
      await controller.configure(
        backend: backend,
        decodeMode: decodeMode,
        reopenIfActive: !codecChanged,
      );
    } else if (previous.decodeMode != decodeMode) {
      await controller.setDecodeMode(decodeMode, reopen: !codecChanged);
    }
    await persistSettings(
      (store.AppSettings current) => current.copyWith(
        playerBackend: backend,
        decodeMode: decodeMode,
      ),
    );
    if (!codecChanged) return;
    // The negotiated stream was resolved for the old decoder, so the next
    // episode preload is stale too.
    _prewarmed = false;
    _prewarmTimer?.cancel();
    _prewarmTimer = null;
    unawaited(_cancelPreload());
    await _startStream(startAt: position, autoPlay: wasPlaying);
  }

  Future<void> setSpeed(double rate) async {
    _state = _state.copyWith(speed: rate);
    _notify();
    await player.setSpeed(rate);
    await persistSettings(
      (store.AppSettings settings) => settings.copyWith(defaultSpeed: rate),
    );
  }

  /// Transient rate used by the phone long-press boost; never persisted.
  Future<void> setTemporarySpeed(double? rate) async {
    if (rate == null) {
      _state = _state.copyWith(clearTemporarySpeed: true);
      _notify();
      await player.setSpeed(_state.speed);
      return;
    }
    _state = _state.copyWith(temporarySpeed: rate, clearTemporarySpeed: false);
    _notify();
    await player.setSpeed(rate);
  }

  /// Control Center / Lock Screen transport (and headset) commands.
  Future<void> handleRemoteCommand(PlayerRemoteCommand cmd) async {
    switch (cmd) {
      case PlayerRemoteCommand.play:
        await play();
      case PlayerRemoteCommand.pause:
        await pause();
      case PlayerRemoteCommand.togglePlayPause:
        if (_state.playing) {
          await pause();
        } else {
          await play();
        }
      case PlayerRemoteCommand.nextEpisode:
        await nextEpisode();
      case PlayerRemoteCommand.previousEpisode:
        await previousEpisode();
    }
  }

  Future<void> rotate(int degrees) async {
    if (degrees != 0 && degrees != 90 && degrees != 180 && degrees != 270) {
      return;
    }
    _state = _state.copyWith(rotation: degrees);
    _notify();
    await player.setRotationDegrees(degrees);
    await persistSettings(
      (store.AppSettings settings) =>
          settings.copyWith(rotationDegrees: degrees),
    );
  }

  Future<void> setAspect(AspectMode mode) async {
    _state = _state.copyWith(aspect: mode);
    _notify();
    await player.setAspectMode(mode);
    await persistSettings(
      (store.AppSettings settings) => settings.copyWith(
        aspectMode: store.AspectMode.values.firstWhere(
          (store.AspectMode value) => value.name == mode.name,
          orElse: () => store.AspectMode.fit,
        ),
      ),
    );
  }

  Future<void> setDanmakuEnabled(bool enabled) async {
    await persistSettings(
      (store.AppSettings settings) =>
          settings.copyWith(danmakuEnabled: enabled),
    );
  }

  Future<void> setSleepTimer(SleepTimerOption option) async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (option != SleepTimerOption.off &&
        option != SleepTimerOption.endOfEpisode) {
      final minutes = switch (option) {
        SleepTimerOption.minutes15 => 15,
        SleepTimerOption.minutes30 => 30,
        SleepTimerOption.minutes60 => 60,
        _ => 0,
      };
      if (minutes > 0) {
        _sleepTimer = Timer(Duration(minutes: minutes), () {
          if (_disposed) return;
          unawaited(pause());
          unawaited(setSleepTimer(SleepTimerOption.off));
        });
      }
    }
    _state = _state.copyWith(sleepTimer: option);
    _notify();
  }

  /// Retry from the error card: one fresh proxy resolve and resume.
  Future<void> retry() async {
    _retried = false;
    _state = _state.copyWith(loading: true, clearFatalError: true);
    _notify();
    await _startStream(startAt: _state.snapshot.position, autoPlay: true);
  }

  /// Error-card action: jump to the episode tray to pick something else.
  void backToEpisodes() {
    _state = _state.copyWith(
      hudVisible: true,
      trayOpen: true,
      clearFatalError: true,
    );
    _notify();
  }

  /// Plays the advertised next season once it becomes available.
  Future<void> playNextSeason() async {
    final next = _state.nextSeason;
    if (next == null) return;
    final episodeId = next.series.firstEpisodeId;
    if (episodeId == null || next.upcoming || next.series.upcoming) return;
    _state = _state.copyWith(clearNextSeason: true);
    _notify();
    await _openSeries(next.series.id, episodeId);
  }

  // -------------------------------------------------------------------------
  // Persistence and teardown
  // -------------------------------------------------------------------------

  /// Drift resume point, written every five seconds and on pause/exit.
  ///
  /// The cloud copy is throttled by [_cloudProgressInterval]; pass
  /// [forceCloud] on pause/completion/exit so the final position always lands.
  Future<void> saveProgress({bool forceCloud = false}) async {
    final detail = _state.detail;
    final episode = _state.episode;
    if (detail == null || episode == null) return;
    final position = _state.snapshot.position;
    final duration = _state.snapshot.duration;
    if (position <= Duration.zero && duration <= Duration.zero) return;
    try {
      await database.saveHistory(
        seriesId: detail.id,
        title: detail.title,
        coverUrl: detail.coverUrl,
        episodeId: episode.id,
        // Display number: a vendor row with neither `vid_index` nor `number`
        // arrives as 0, which would read back as "episode 1" forever.
        episodeIndex: episode.number > 0
            ? episode.number
            : _state.episodeIndex + 1,
        positionMs: position.inMilliseconds,
        durationMs: duration.inMilliseconds,
        totalEpisodes: _state.totalEpisodes,
      );
    } catch (error) {
      debugPrint('redfruit: saveHistory failed — $error');
    }
    await _uploadCloudProgress(
      detail: detail,
      episode: episode,
      position: position,
      duration: duration,
      force: forceCloud,
    );
  }

  /// Uploads the resume point when signed in, at most once per
  /// [_cloudProgressInterval] unless [force] is set.
  Future<void> _uploadCloudProgress({
    required SeriesDetailDto detail,
    required EpisodeRefDto episode,
    required Duration position,
    required Duration duration,
    required bool force,
  }) async {
    if (position <= Duration.zero) return;
    final now = DateTime.now();
    final last = _lastCloudUploadAt;
    if (!force &&
        last != null &&
        now.difference(last) < _cloudProgressInterval) {
      return;
    }
    String? credentials;
    try {
      credentials = credentialsProvider?.call();
    } catch (error) {
      debugPrint('redfruit: progress credentials unavailable — $error');
      return;
    }
    if (credentials == null) return;
    _lastCloudUploadAt = now;
    final total = duration.inMilliseconds;
    final watched = position.inMilliseconds;
    try {
      await bridge.uploadCloudProgress(
        credentialsJson: credentials,
        episodeCount: _state.totalEpisodes,
        progress: CloudProgressDto(
          seriesId: detail.id,
          episodeId: episode.id,
          vidIndex: _state.episodeIndex,
          currentPlayMs: watched,
          totalMs: total,
          progressRate: total > 0 ? (watched / total).clamp(0.0, 1.0) : 0.0,
          readTimestampMs: now.millisecondsSinceEpoch,
          title: detail.title,
          coverUrl: detail.coverUrl,
        ),
      );
    } catch (error) {
      debugPrint('redfruit: cloud progress upload failed — $error');
    }
  }

  /// Final save, proxy teardown, preload cancel, PiP hand-off and wake release.
  Future<void> exit() async {
    await saveProgress(forceCloud: true);
    unawaited(_cancelPreload());
    final token = _streamToken;
    _streamToken = null;
    if (token != null) await _stopProxy(token);
    await player.pause();
    // Leaving the player must never leave a floating PiP window or a stale
    // Now Playing card behind it.
    final backend = player;
    if (backend is MobileMediaCapabilities) {
      final caps = backend as MobileMediaCapabilities;
      unawaited(caps.setAutoPip(false));
      unawaited(caps.clearNowPlaying());
    }
    await _setWakelock(false);
  }

  Future<void> _setWakelock(bool enabled) async {
    if (_wakelockOn == enabled) return;
    _wakelockOn = enabled;
    try {
      await WakelockPlus.toggle(enable: enabled);
    } catch (error) {
      // Widget tests and desktop previews have no wakelock platform channel.
      debugPrint('redfruit: wakelock unavailable — $error');
    }
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_cancelPreload());
    _progressTimer?.cancel();
    _prewarmTimer?.cancel();
    _sleepTimer?.cancel();
    _seekBadgeTimer?.cancel();
    _hudHideTimer?.cancel();
    _hudInactivityTimer?.cancel();
    _episodeBannerTimer?.cancel();
    _progressTimer = null;
    _prewarmTimer = null;
    _sleepTimer = null;
    _seekBadgeTimer = null;
    _hudHideTimer = null;
    _hudInactivityTimer = null;
    _episodeBannerTimer = null;
    playback.dispose();
    unawaited(_setWakelock(false));
    super.dispose();
  }
}
