// SPDX-License-Identifier: GPL-3.0-only
// Quiet persistent progress hairline drawn over the picture with the HUD away.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/player/player_controller.dart';
import '../../design/theme_tokens.dart';

/// Three-pixel resume indicator that never intercepts a key or a tap.
///
/// Position lives on the playback notifier and is painted straight through
/// [CustomPaint]'s `repaint`, so a 4 Hz tick repaints three pixels instead of
/// rebuilding the player route.
class PersistentProgressStrip extends StatefulWidget {
  const PersistentProgressStrip({super.key, required this.playback});

  final ValueListenable<PlayerSnapshot> playback;

  @override
  State<PersistentProgressStrip> createState() =>
      _PersistentProgressStripState();
}

class _PersistentProgressStripState extends State<PersistentProgressStrip> {
  /// Hoisted out of the paint path: `MediaQuery` is read once per dependency
  /// change, never on a playback tick.
  double _width = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _width = MediaQuery.sizeOf(context).width;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return IgnorePointer(
      ignoring: true,
      child: ExcludeFocus(
        child: ValueListenableBuilder<PlayerSnapshot>(
          valueListenable: widget.playback,
          builder:
              (BuildContext context, PlayerSnapshot snapshot, Widget? child) {
                return Semantics(
                  label: 'progress',
                  value: '${(_fraction(snapshot) * 100).round()}%',
                  child: child,
                );
              },
          child: RepaintBoundary(
            child: SizedBox(
              height: 3,
              width: double.infinity,
              child: CustomPaint(
                painter: _ProgressStripPainter(
                  playback: widget.playback,
                  width: _width,
                  accent: tokens.accent,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

double _fraction(PlayerSnapshot snapshot) {
  final total = snapshot.duration.inMilliseconds;
  if (total <= 0) return 0;
  return (snapshot.position.inMilliseconds / total).clamp(0.0, 1.0);
}

class _ProgressStripPainter extends CustomPainter {
  _ProgressStripPainter({
    required this.playback,
    required this.width,
    required this.accent,
  }) : super(repaint: playback);

  final ValueListenable<PlayerSnapshot> playback;
  final double width;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final total = size.width > 0 ? size.width : width;
    if (total <= 0) return;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, total, size.height),
      Paint()..color = const Color(0x33000000),
    );
    final fraction = _fraction(playback.value);
    if (fraction <= 0) return;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, total * fraction, size.height),
      Paint()..color = accent,
    );
  }

  @override
  bool shouldRepaint(covariant _ProgressStripPainter oldDelegate) =>
      oldDelegate.playback != playback ||
      oldDelegate.width != width ||
      oldDelegate.accent != accent;
}
