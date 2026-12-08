// SPDX-License-Identifier: GPL-3.0-only
// Small on-screen readout of the live Flutter frame statistics.
//
// Phase 0 of docs/plan/17-PERFORMANCE-AND-UI-PLAN.md: mounted from the
// `MaterialApp.router(builder:)` Stack so it sits above the Navigator and
// therefore appears on every route — including the detail and player routes,
// which are siblings of the shell tabs and unreachable from `AppShell`.

import 'package:flutter/material.dart';

import '../../core/frame_stats.dart';

/// Self-contained badge (no [Positioned] — it must work inside the plain
/// `Stack` produced by `MaterialApp.builder`).
///
/// Wrapped in its own [RepaintBoundary] so the 4 Hz text update never
/// invalidates the routed screen's layer.
class FrameStatsBadge extends StatelessWidget {
  const FrameStatsBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        child: ValueListenableBuilder<FrameStats>(
          valueListenable: FrameStatsCollector.instance.listenable,
          builder: (BuildContext context, FrameStats stats, _) {
            if (stats.sampleCount == 0) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(top: 10, left: 10),
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xCC101216),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${stats.p50Ms.toStringAsFixed(0)}/'
                    '${stats.p90Ms.toStringAsFixed(0)}/'
                    '${stats.maxMs.toStringAsFixed(0)}ms '
                    'b${stats.buildMsP90.toStringAsFixed(0)} '
                    'r${stats.rasterMsP90.toStringAsFixed(0)}',
                    key: const ValueKey<String>('frame-stats-badge'),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFE6E6E6),
                      fontFamily: 'monospace',
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
