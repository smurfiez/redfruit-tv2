// SPDX-License-Identifier: GPL-3.0-only
// UI frame-timing instrumentation for the whole app.
//
// Phase 0 of docs/plan/17-PERFORMANCE-AND-UI-PLAN.md: the app previously had no
// Flutter frame instrumentation at all. `SchedulerBinding.addTimingsCallback`
// is registered exactly once from `main.dart`, keeps a fixed ring buffer of the
// last 120 `FrameTiming` entries and recomputes derived percentiles at most 4x
// per second so the badge never becomes its own jank source.

import 'dart:ui' show FramePhase;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Derived frame statistics over the last 120 frames.
///
/// Exposes aggregates only; the raw [FrameTiming] ring buffer stays private so
/// consumers cannot cheaply rebuild from it (and so `==` below stays cheap).
@immutable
class FrameStats {
  const FrameStats({
    this.p50Ms = 0,
    this.p90Ms = 0,
    this.maxMs = 0,
    this.buildMsP90 = 0,
    this.rasterMsP90 = 0,
    this.droppedOver16 = 0,
    this.droppedOver33 = 0,
    this.sampleCount = 0,
  });

  final double p50Ms;
  final double p90Ms;
  final double maxMs;
  final double buildMsP90;
  final double rasterMsP90;

  /// Frames in the buffer whose total span exceeded 16.7 ms / 33 ms.
  final int droppedOver16;
  final int droppedOver33;

  /// Frames currently in the ring buffer.
  final int sampleCount;

  static const FrameStats empty = FrameStats();

  @override
  bool operator ==(Object other) =>
      other is FrameStats &&
      other.p50Ms == p50Ms &&
      other.p90Ms == p90Ms &&
      other.maxMs == maxMs &&
      other.buildMsP90 == buildMsP90 &&
      other.rasterMsP90 == rasterMsP90 &&
      other.droppedOver16 == droppedOver16 &&
      other.droppedOver33 == droppedOver33 &&
      other.sampleCount == sampleCount;

  @override
  int get hashCode => Object.hash(
    p50Ms,
    p90Ms,
    maxMs,
    buildMsP90,
    rasterMsP90,
    droppedOver16,
    droppedOver33,
    sampleCount,
  );

  @override
  String toString() =>
      'FrameStats(p50=${p50Ms.toStringAsFixed(1)}ms p90=${p90Ms.toStringAsFixed(1)}ms '
      'max=${maxMs.toStringAsFixed(1)}ms build90=${buildMsP90.toStringAsFixed(1)}ms '
      'raster90=${rasterMsP90.toStringAsFixed(1)}ms '
      '>$droppedOver16/>$droppedOver33 n=$sampleCount)';
}

/// Collects `FrameTiming` samples into a fixed ring buffer and publishes
/// derived percentiles through a [ValueListenable].
///
/// The listener registered in [start] stays attached for the app's lifetime;
/// derived values are recomputed at most every 250 ms, regardless of how fast
/// the raster thread reports frames.
class FrameStatsCollector {
  FrameStatsCollector._();

  static final FrameStatsCollector instance = FrameStatsCollector._();

  static const int window = 120;
  static const Duration _recomputeInterval = Duration(milliseconds: 250);

  final List<FrameTiming> _buffer = <FrameTiming>[];
  final ValueNotifier<FrameStats> _stats = ValueNotifier<FrameStats>(
    FrameStats.empty,
  );

  /// Whether [start] has run; `main.dart` calls [start] once.
  bool _started = false;
  Duration _lastRecompute = Duration.zero;

  /// The latest derived stats. Listening widgets should use [listenable].
  FrameStats get stats => _stats.value;

  /// The stats as a [ValueListenable]; `ValueNotifier` only fires when the
  /// derived values actually change.
  ValueListenable<FrameStats> get listenable => _stats;

  /// Registers the frame-timing callback. Call once from `main()` after
  /// `WidgetsFlutterBinding.ensureInitialized()`.
  void start() {
    if (_started) return;
    _started = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void _onTimings(List<FrameTiming> timings) {
    _buffer.addAll(timings);
    if (_buffer.length > window) {
      _buffer.removeRange(0, _buffer.length - window);
    }
    // Recompute at most 4x/second. The newest timestamp in the batch is a
    // monotonic "now" that keeps successive batches ordered.
    final Duration newest = Duration(
      microseconds: timings.last.timestampInMicroseconds(FramePhase.buildStart),
    );
    if (newest - _lastRecompute < _recomputeInterval) {
      return;
    }
    _lastRecompute = newest;
    _recompute();
  }

  void _recompute() {
    final int n = _buffer.length;
    if (n == 0) return;
    final List<int> spans = _buffer.map((FrameTiming t) => t.totalSpan.inMicroseconds).toList()
      ..sort();
    final List<int> builds = _buffer
        .map((FrameTiming t) => t.buildDuration.inMicroseconds)
        .toList()
      ..sort();
    final List<int> rasters = _buffer
        .map((FrameTiming t) => t.rasterDuration.inMicroseconds)
        .toList()
      ..sort();
    final FrameStats stats = FrameStats(
      p50Ms: _percentileMicros(spans, 0.50) / 1000.0,
      p90Ms: _percentileMicros(spans, 0.90) / 1000.0,
      maxMs: spans.last / 1000.0,
      buildMsP90: _percentileMicros(builds, 0.90) / 1000.0,
      rasterMsP90: _percentileMicros(rasters, 0.90) / 1000.0,
      droppedOver16: _buffer
          .where((FrameTiming t) => t.totalSpan > const Duration(microseconds: 16700))
          .length,
      droppedOver33: _buffer
          .where((FrameTiming t) => t.totalSpan > const Duration(microseconds: 33000))
          .length,
      sampleCount: n,
    );
    // ValueNotifier short-circuits on ==; FrameStats implements it.
    _stats.value = stats;
  }

  static double _percentileMicros(List<int> sorted, double p) {
    if (sorted.isEmpty) return 0;
    final int index = (p * (sorted.length - 1)).round();
    return sorted[index].toDouble();
  }
}
