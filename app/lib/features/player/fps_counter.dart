// SPDX-License-Identifier: GPL-3.0-only
// Live rendered-FPS badge shown when the "FPS Counter" setting is enabled.

import 'package:flutter/material.dart';

import '../../core/player/player_controller.dart';

/// A small monospace frames-per-second pill driven by the shared player.
///
/// Returns an empty box until the backend reports a measurable rate, so it
/// never flashes "0 fps" while a stream is loading or paused.
class FpsCounterBadge extends StatelessWidget {
  const FpsCounterBadge({super.key, required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<PlayerSnapshot>(
      stream: player.snapshots,
      initialData: player.current,
      builder: (BuildContext context, AsyncSnapshot<PlayerSnapshot> snapshot) {
        final double fps = snapshot.data?.fps ?? 0;
        if (fps <= 0) return const SizedBox.shrink();
        return Positioned(
          top: 12,
          right: 16,
          child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xCC101216),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${fps.toStringAsFixed(0)} fps',
                key: const ValueKey<String>('fps-counter'),
                style: const TextStyle(
                  fontSize: 13,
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
    );
  }
}