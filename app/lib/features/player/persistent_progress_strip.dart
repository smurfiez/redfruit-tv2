// SPDX-License-Identifier: GPL-3.0-only
// Quiet persistent progress hairline drawn over the picture with the HUD away.

import 'package:flutter/material.dart';

import '../../design/theme_tokens.dart';

/// Three-pixel resume indicator that never intercepts a key or a tap.
class PersistentProgressStrip extends StatelessWidget {
  const PersistentProgressStrip({
    super.key,
    required this.position,
    required this.duration,
  });

  final Duration position;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final total = duration.inMilliseconds;
    final fraction =
        total <= 0 ? 0.0 : (position.inMilliseconds / total).clamp(0.0, 1.0);

    return IgnorePointer(
      ignoring: true,
      child: ExcludeFocus(
        child: Semantics(
          label: 'progress',
          value: '${(fraction * 100).round()}%',
          child: SizedBox(
            height: 3,
            child: Stack(
              children: <Widget>[
                const Positioned.fill(
                  child: ColoredBox(color: Color(0x33000000)),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: MediaQuery.sizeOf(context).width * fraction,
                  child: ColoredBox(color: tokens.accent),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
