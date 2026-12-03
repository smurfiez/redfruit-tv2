// SPDX-License-Identifier: GPL-3.0-only
// Canvas danmaku: windowed fetch plus one CustomPainter, zero per-bullet widgets.
//
// The windowed timeline ports `hongguoTV` (`commit 101dc55`)
// `kotlin-tv/app/src/main/java/com/hongguo/tv/ui/player/DanmakuView.kt`.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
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
    required this.position,
    required this.duration,
    required this.playing,
    required this.enabled,
    required this.opacity,
    required this.fontScale,
    required this.maxLanes,
  });

  final String seriesId;
  final String episodeId;
  final Duration position;
  final Duration duration;
  final bool playing;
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

  late final Ticker _ticker = createTicker(_onTick);

  /// Single repaint clock: every tick updates the value, which drives the
  /// painter's repaint without rebuilding the widget subtree.
  final ValueNotifier<double> _clockMs = ValueNotifier<double>(0);
  final Map<String, TextPainter> textCache = <String, TextPainter>{};

  List<DanmakuDto> _items = const <DanmakuDto>[];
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

  @override
  void initState() {
    super.initState();
    _syncClock();
    _maybeFetch();
  }

  @override
  void didUpdateWidget(DanmakuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.episodeId != widget.episodeId ||
        oldWidget.seriesId != widget.seriesId) {
      _items = const <DanmakuDto>[];
      _requestedStart = null;
      _nextStartMs = null;
      _atEnd = false;
      _fetchedWindows.clear();
      textCache.clear();
    }
    if (oldWidget.position != widget.position ||
        oldWidget.playing != widget.playing ||
        oldWidget.episodeId != widget.episodeId) {
      _syncClock();
    }
    _maybeFetch();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clockMs.dispose();
    textCache.clear();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // Windowed fetch
  // -------------------------------------------------------------------------

  Future<void> _maybeFetch() async {
    if (!widget.enabled) return;
    if (_atEnd || _fetching) return;
    final durationMs = widget.duration.inMilliseconds;
    if (durationMs <= 0) return;
    final posMs = widget.position.inMilliseconds;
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
      _fetchedWindows.add(start);
      final seen = _items.map((DanmakuDto item) => item.id).toSet();
      final cursor = int.tryParse(window.nextCursor ?? '');
      final next = cursor != null && cursor > start
          ? cursor
          : start + DanmakuOverlay.windowMs;
      setState(() {
        _items = <DanmakuDto>[
          ..._items,
          ...window.items.where((DanmakuDto item) => seen.add(item.id)),
        ];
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

  // -------------------------------------------------------------------------
  // Playback-driven clock
  // -------------------------------------------------------------------------

  void _syncClock() {
    _baseMs = widget.position.inMilliseconds.toDouble();
    _clockMs.value = _baseMs;
    if (!widget.playing || _items.isEmpty) {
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

  /// Bullets currently inside their lane, in newest-first order.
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
    final key = '${item.id}|${fontScale.toStringAsFixed(2)}';
    final cached = textCache[key];
    if (cached != null) return cached;
    final painter = TextPainter(
      text: TextSpan(
        text: item.text,
        style: TextStyle(
          fontSize: 16 * fontScale,
          fontWeight: FontWeight.w600,
          color: _colour(item.color),
          shadows: const <Shadow>[
            Shadow(color: Color(0xCC000000), blurRadius: 3, offset: Offset(1, 1)),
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
    final sorted = List<DanmakuDto>.of(items)
      ..sort((DanmakuDto a, DanmakuDto b) => a.atMs.compareTo(b.atMs));

    for (final item in sorted) {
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
      canvas.saveLayer(
        Rect.fromLTWH(x, y, painter.width + 4, painter.height + 4),
        Paint()..color = Colors.white.withValues(alpha: opacity),
      );
      painter.paint(
        canvas,
        Offset(x, y),
      );
      canvas.restore();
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
