// SPDX-License-Identifier: GPL-3.0-only
// Canvas danmaku: windowed fetch plus one CustomPainter, zero per-bullet widgets.
//
// The windowed timeline ports `hongguoTV` (`commit 101dc55`)
// `kotlin-tv/app/src/main/java/com/hongguo/tv/ui/player/DanmakuView.kt`.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/player/player_controller.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';

/// Rolling danmaku layer over the video surface.
///
/// Fetches one window at a time, never again once the bridge answers
/// `atEnd`, and paints every active bullet from a single [DanmakuPainter].
class DanmakuOverlay extends ConsumerStatefulWidget {
  const DanmakuOverlay({
    super.key,
    required this.seriesId,
    required this.episodeId,
    required this.playback,
    required this.enabled,
    required this.opacity,
    required this.fontScale,
    required this.maxLanes,
  });

  final String seriesId;
  final String episodeId;

  /// 4 Hz playback channel. Listening here keeps bullets and window paging
  /// alive without rebuilding the player route on every position tick.
  final ValueListenable<PlayerSnapshot> playback;
  final bool enabled;
  final double opacity;
  final double fontScale;
  final int maxLanes;

  /// Comments fetched per request.
  static const int windowMs = 30000;

  @override
  ConsumerState<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends ConsumerState<DanmakuOverlay>
    with SingleTickerProviderStateMixin {
  /// One bullet takes this long to cross the screen.
  static const double travelMs = 9000;

  /// Stop extrapolating when the backend has not reported for this long.
  static const double _staleMs = 400;

  /// How far behind the playhead bullets are kept when `_items` is pruned.
  ///
  /// Must stay far larger than [travelMs] (9000 ms), and comfortably larger
  /// than [DanmakuOverlay.windowMs] (30000 ms): a backward seek into an
  /// already-fetched window never refetches it (`_fetchedWindows`), so those
  /// bullets only still exist if they were not pruned. 120000 ms covers
  /// several windows of seek-back. Shrinking this to the visible set deletes
  /// bullets the seek path will never ask for again.
  static const int _retainMs = 120000;

  late final Ticker _ticker = createTicker(_onTick);

  /// Single repaint clock: every tick updates the value, which drives the
  /// painter's repaint without rebuilding the widget subtree.
  final ValueNotifier<double> _clockMs = ValueNotifier<double>(0);
  final Map<String, TextPainter> textCache = <String, TextPainter>{};

  List<DanmakuDto> _items = const <DanmakuDto>[];

  /// Every bullet id ever appended for this timeline. Persistent so an append
  /// costs O(fetched items) instead of rebuilding a set from `_items`.
  final Set<String> _seen = <String>{};

  double _baseMs = 0;
  Duration _elapsedAtSync = Duration.zero;
  Duration _lastElapsed = Duration.zero;
  int? _requestedStart;

  /// Windows already fetched for the current episode, keyed by `startMs`.
  final Set<int> _fetchedWindows = <int>{};

  /// Cursor of the next window to fetch, in milliseconds. `null` until the
  /// first window has been answered; reset when the episode changes.
  int? _nextStartMs;
  bool _atEnd = false;
  bool _fetching = false;

  /// Episode the timeline state above belongs to; a change clears it.
  String _timeline = '';

  String get _timelineKey => '${widget.seriesId}/${widget.episodeId}';

  @override
  void initState() {
    super.initState();
    _timeline = _timelineKey;
    widget.playback.addListener(_onPlaybackChanged);
    _syncClock();
    _maybeFetch();
  }

  @override
  void didUpdateWidget(DanmakuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playback != widget.playback) {
      oldWidget.playback.removeListener(_onPlaybackChanged);
      widget.playback.addListener(_onPlaybackChanged);
    }
    if (oldWidget.episodeId != widget.episodeId ||
        oldWidget.seriesId != widget.seriesId) {
      _resetTimeline();
      _syncClock();
      _maybeFetch();
    } else if (oldWidget.enabled != widget.enabled) {
      _maybeFetch();
    }
  }

  @override
  void dispose() {
    widget.playback.removeListener(_onPlaybackChanged);
    _ticker.dispose();
    _clockMs.dispose();
    textCache.clear();
    super.dispose();
  }

  /// The 4 Hz feed: clock and window paging both hang off it.
  void _onPlaybackChanged() {
    if (!mounted) return;
    if (_timeline != _timelineKey) _resetTimeline();
    _syncClock();
    _maybeFetch();
  }

  /// Drops the previous episode's bullets and paging cursor.
  void _resetTimeline() {
    _timeline = _timelineKey;
    _items = const <DanmakuDto>[];
    _seen.clear();
    _requestedStart = null;
    _nextStartMs = null;
    _atEnd = false;
    _fetchedWindows.clear();
    textCache.clear();
  }

  // -------------------------------------------------------------------------
  // Windowed fetch
  // -------------------------------------------------------------------------

  Future<void> _maybeFetch() async {
    final snapshot = widget.playback.value;
    if (!widget.enabled) return;
    if (_atEnd || _fetching) return;
    final durationMs = snapshot.duration.inMilliseconds;
    if (durationMs <= 0) return;
    final posMs = snapshot.position.inMilliseconds;
    if (posMs < 0) return;
    // Seek support: when playback jumps outside the already-fetched range,
    // snap the cursor back to the window containing the new position — only if
    // that window has not already been fetched.
    final posWindow = (posMs ~/ DanmakuOverlay.windowMs) * DanmakuOverlay.windowMs;
    if (_nextStartMs != null &&
        (posMs >= _nextStartMs! ||
            posWindow < _nextStartMs! - DanmakuOverlay.windowMs)) {
      if (!_fetchedWindows.contains(posWindow)) {
        _nextStartMs = posWindow;
        _requestedStart = null;
        _atEnd = posMs >= durationMs;
      }
    }
    if (_atEnd) return;
    final start = _nextStartMs ?? posWindow;
    // Prefetch the next window only once playback is within 5 seconds of it
    // (the initial load, where `_nextStartMs` is still null, always fetches).
    if (_nextStartMs != null && posMs + 5000 < start) return;
    // Never ask for a window that starts at the very end of the episode.
    if (start >= durationMs) {
      _atEnd = true;
      return;
    }
    if (_fetchedWindows.contains(start) || start == _requestedStart) return;
    _requestedStart = start;
    _fetching = true;
    try {
      final DanmakuWindowDto window =
          await ref.read(bridgeProvider).timedDanmaku(
                seriesId: widget.seriesId,
                episodeId: widget.episodeId,
                startMs: start,
                // The FULL episode duration: Rust rejects windows where
                // `start_ms >= duration_ms` and marks `at_end` against it.
                durationMs: durationMs,
              );
      if (!mounted) return;
      // The episode can change while the fetch is in flight; the reset above
      // already cleared the timeline, so this window belongs to the old one.
      if (_timeline != _timelineKey) return;
      _fetchedWindows.add(start);
      final cursor = int.tryParse(window.nextCursor ?? '');
      final next = cursor != null && cursor > start
          ? cursor
          : start + DanmakuOverlay.windowMs;
      setState(() {
        // Appends are not time-ordered: a backward seek can append an earlier
        // window after later ones, and lane packing is a greedy first-fit over
        // iteration order. Sort here, once per append, so `paint()` can walk
        // `items` as-is.
        final appended = <DanmakuDto>[
          ..._items,
          ...window.items.where((DanmakuDto item) => _seen.add(item.id)),
        ]..sort((DanmakuDto a, DanmakuDto b) => a.atMs.compareTo(b.atMs));
        _items = _prune(appended, _clockMs.value);
        _nextStartMs = next;
        _atEnd = window.atEnd || next >= durationMs;
        _fetching = false;
      });
      _syncClock();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _fetching = false;
        _requestedStart = null;
      });
      debugPrint('redfruit: timed_danmaku failed — $error');
    }
  }

  /// Drops bullets that can no longer be painted, keeping ascending order.
  ///
  /// The retain window is [_retainMs], not the visible window: see its doc for
  /// why a seek backward depends on the extra history staying in `_items`.
  /// A filtered rebuild is used (never a `Set`) so `atMs` order is preserved.
  List<DanmakuDto> _prune(List<DanmakuDto> items, double nowMs) {
    final horizonMs = nowMs - _retainMs;
    return items
        .where((DanmakuDto item) => item.atMs + travelMs >= horizonMs)
        .toList(growable: false);
  }

  // -------------------------------------------------------------------------
  // Playback-driven clock
  // -------------------------------------------------------------------------

  void _syncClock() {
    final snapshot = widget.playback.value;
    _baseMs = snapshot.position.inMilliseconds.toDouble();
    _clockMs.value = _baseMs;
    if (snapshot.state != PlayerLifecycle.playing || _items.isEmpty) {
      if (_ticker.isActive) _ticker.stop();
      return;
    }
    if (_ticker.isActive) {
      _elapsedAtSync = _lastElapsed;
      return;
    }
    _elapsedAtSync = Duration.zero;
    _lastElapsed = Duration.zero;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    _lastElapsed = elapsed;
    final delta = elapsed - _elapsedAtSync;
    if (delta.inMilliseconds > _staleMs) {
      // The player stopped reporting: freeze instead of inventing motion.
      _clockMs.value = _baseMs + _staleMs;
      _ticker.stop();
      return;
    }
    _clockMs.value = _baseMs + delta.inMicroseconds / 1000.0;
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: const ValueKey<String>('player-danmaku'),
      child: IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(
            key: const ValueKey<String>('player-danmaku-canvas'),
            painter: DanmakuPainter(
              items: _items,
              clockMs: _clockMs,
              opacity: widget.opacity,
              fontScale: widget.fontScale,
              maxLanes: widget.maxLanes,
              travelMs: travelMs,
              textCache: textCache,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

/// Paints every active bullet: no widget exists per comment.
class DanmakuPainter extends CustomPainter {
  DanmakuPainter({
    required this.items,
    required ValueNotifier<double> clockMs,
    required this.opacity,
    required this.fontScale,
    required this.maxLanes,
    required this.travelMs,
    required this.textCache,
  }) : clockMs = clockMs, super(repaint: clockMs);

  final List<DanmakuDto> items;

  /// Live playback clock in milliseconds; the painter repaints whenever the
  /// value changes, so ticks render without a widget rebuild.
  final ValueNotifier<double> clockMs;
  final double opacity;
  final double fontScale;
  final int maxLanes;
  final double travelMs;

  /// Layout cache owned by the overlay so frames never re-shape text.
  final Map<String, TextPainter> textCache;

  /// Bullets currently inside their lane, in ascending `atMs` order.
  ///
  /// `items` is kept sorted by the overlay, and `where` preserves that order.
  List<DanmakuDto> get visible {
    final nowMs = clockMs.value;
    return items
        .where(
          (DanmakuDto item) =>
              nowMs >= item.atMs && nowMs <= item.atMs + travelMs,
        )
        .toList(growable: false);
  }

  TextPainter _layout(DanmakuDto item) {
    // Opacity is baked into the span, so it belongs in the key. It comes from
    // a slider, so it is quantised to the same 2-decimal precision as
    // `fontScale` instead of minting a cache entry per raw double.
    final key = '${item.id}|${fontScale.toStringAsFixed(2)}|${_alphaKey()}';
    final cached = textCache[key];
    if (cached != null) return cached;
    final painter = TextPainter(
      text: TextSpan(
        text: item.text,
        style: TextStyle(
          fontSize: 16 * fontScale,
          fontWeight: FontWeight.w600,
          color: _faded(_colour(item.color)),
          shadows: <Shadow>[
            Shadow(
              color: _faded(const Color(0xCC000000)),
              blurRadius: 3,
              offset: const Offset(1, 1),
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    if (textCache.length > 240) textCache.clear();
    textCache[key] = painter;
    return painter;
  }

  /// Quantised opacity, used for the layout cache key.
  int _alphaKey() => (opacity * 100).round();

  /// Scales both the text and its shadow by [opacity].
  ///
  /// Scaling the shadow is required too: leaving it at full strength makes the
  /// fade look broken. This is per-source alpha, not a composited layer
  /// multiply, so glyph/shadow overlap is a shade brighter than the old
  /// `saveLayer` version — close enough to be invisible, not bit-identical.
  Color _faded(Color colour) => colour.withValues(alpha: colour.a * opacity);

  static Color _colour(String? hex) {
    if (hex == null || hex.isEmpty) return RedfruitTokens.mediaHudLabel;
    final digits = hex.replaceFirst('#', '');
    final value = int.tryParse(digits, radix: 16);
    if (value == null) return RedfruitTokens.mediaHudLabel;
    return Color(digits.length <= 6 ? (0xFF000000 | value) : value);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (items.isEmpty || size.width <= 0 || size.height <= 0) return;
    final nowMs = clockMs.value;
    if (nowMs < 0) return;
    final lanes = maxLanes < 1 ? 1 : maxLanes;
    final laneHeight = 18 * fontScale + 10;
    final topPadding = 24.0;
    final laneFreeAt = List<double>.filled(lanes, double.negativeInfinity);
    // `items` already arrives sorted by `atMs` (sorted once per append in the
    // overlay), so lane packing iterates it in time order with no copy here.
    for (final item in items) {
      final startMs = item.atMs.toDouble();
      final endMs = startMs + travelMs;
      if (nowMs > endMs) continue;
      // Layout first: how long a bullet blocks its lane depends on its width.
      final painter = _layout(item);
      // A bullet at `v = (screen + text) / travelMs` clears the right edge
      // (plus a small gap) after this many milliseconds — well before the
      // full travel time is over, so the lane frees up early.
      final speed = (size.width + painter.width) / travelMs;
      final clearMs = (painter.width + 36.0) / speed;
      var lane = -1;
      for (var index = 0; index < lanes; index++) {
        if (laneFreeAt[index] <= startMs) {
          lane = index;
          break;
        }
      }
      if (lane < 0) continue;
      // Keep the floor so a much narrower bullet cannot overtake its
      // predecessor in the same lane.
      laneFreeAt[lane] = math.max(startMs + clearMs, startMs + 1200);
      if (nowMs < startMs) continue;
      final progress = ((nowMs - startMs) / travelMs).clamp(0.0, 1.0);
      final x = size.width - progress * (size.width + painter.width);
      final y = topPadding + lane * laneHeight;
      if (y + painter.height > size.height) continue;
      // Opacity is already baked into the layout (text and shadow alpha), so
      // this is a plain draw: no offscreen layer per bullet per frame.
      painter.paint(canvas, Offset(x, y));
    }
  }

  @override
  bool shouldRepaint(covariant DanmakuPainter oldDelegate) =>
      oldDelegate.items != items ||
      oldDelegate.clockMs != clockMs ||
      oldDelegate.opacity != opacity ||
      oldDelegate.fontScale != fontScale ||
      oldDelegate.maxLanes != maxLanes;
}
