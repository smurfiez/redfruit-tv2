// SPDX-License-Identifier: GPL-3.0-only
// Shell that floats the glass pill navigation above every primary route.

import 'package:flutter/material.dart';

import '../design/glass_pill_bar.dart';

/// Lets screens inside `ShellRoute` move focus up to [GlassPillNavBar] and
/// register their primary entry node for `DOWN` traversal from the bar.
class AppShellFocus extends InheritedWidget {
  const AppShellFocus({
    super.key,
    required this.focusNavBar,
    required this.registerContentFocus,
    required super.child,
  });

  final VoidCallback focusNavBar;
  final void Function(FocusNode? node) registerContentFocus;

  static AppShellFocus? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppShellFocus>();

  @override
  bool updateShouldNotify(AppShellFocus oldWidget) => false;
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.currentPath, required this.child});

  final String currentPath;
  final Widget child;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final GlassPillNavController _navController = GlassPillNavController();
  FocusNode? _contentFocusNode;

  void _focusNavBar() {
    _navController.focusActiveTab();
  }

  void _registerContentFocus(FocusNode? node) {
    _contentFocusNode = node;
  }

  void _focusContent() {
    final target = _contentFocusNode;
    if (target != null && target.canRequestFocus && target.context != null) {
      target.requestFocus();
      return;
    }
    FocusManager.instance.primaryFocus?.focusInDirection(
      TraversalDirection.down,
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppShellFocus(
      focusNavBar: _focusNavBar,
      registerContentFocus: _registerContentFocus,
      child: Scaffold(
        body: Stack(
          children: <Widget>[
            Positioned.fill(
              child: Padding(
                // Reserve the floating bar's band so content never sits under it.
                padding: const EdgeInsets.only(top: 88),
                child: widget.child,
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: RepaintBoundary(
                child: GlassPillNavBar(
                  currentPath: widget.currentPath,
                  controller: _navController,
                  onMoveDown: _focusContent,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
