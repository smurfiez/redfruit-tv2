// SPDX-License-Identifier: GPL-3.0-only
// Shell that floats the glass pill navigation above every primary route.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/focus/remote_key_handler.dart';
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
  final FocusScopeNode _contentScopeNode = FocusScopeNode(
    debugLabel: 'shell-content-scope',
  );
  FocusNode? _contentFocusNode;

  @override
  void dispose() {
    _contentScopeNode.dispose();
    super.dispose();
  }

  void _focusNavBar() {
    _navController.focusActive();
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
    final moved =
        FocusManager.instance.primaryFocus?.focusInDirection(
          TraversalDirection.down,
        ) ??
        false;
    if (!moved && _contentScopeNode.context != null) {
      _contentScopeNode.requestFocus();
    }
  }

  KeyEventResult _onContentKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) != RemoteAction.up) {
      return KeyEventResult.ignored;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary.focusInDirection(TraversalDirection.up)) {
      return KeyEventResult.handled;
    }
    if (_navController.focusActive()) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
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
                child: FocusScope(
                  node: _contentScopeNode,
                  child: Focus(
                    skipTraversal: true,
                    canRequestFocus: false,
                    onKeyEvent: _onContentKey,
                    child: widget.child,
                  ),
                ),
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
