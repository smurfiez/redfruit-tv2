// SPDX-License-Identifier: GPL-3.0-only
// Clean Phase 3 route placeholders; Phase 4 replaces each with its screen.

import 'package:flutter/material.dart';

import '../design/theme_tokens.dart';

class RoutePlaceholder extends StatelessWidget {
  const RoutePlaceholder({
    super.key,
    required this.title,
    required this.body,
    this.fullscreen = false,
  });

  final String title;
  final String body;

  /// Full-screen routes (detail, player) hide the nav bar and pad differently.
  final bool fullscreen;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    // A focusable content region, so DOWN from the nav bar has a target.
    return Focus(
      canRequestFocus: true,
      child: Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: fullscreen ? 64 : 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w400,
                color: tokens.labelSecondary,
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }
}
