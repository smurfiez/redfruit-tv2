// SPDX-License-Identifier: GPL-3.0-only
// Shell that floats the glass pill navigation above every primary route.

import 'package:flutter/material.dart';

import '../design/glass_pill_bar.dart';

class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.currentPath, required this.child});

  final String currentPath;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: Padding(
              // Reserve the floating bar's band so content never sits under it.
              padding: const EdgeInsets.only(top: 88),
              child: child,
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: RepaintBoundary(
              child: GlassPillNavBar(currentPath: currentPath),
            ),
          ),
        ],
      ),
    );
  }
}
