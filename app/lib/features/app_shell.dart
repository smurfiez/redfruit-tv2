// SPDX-License-Identifier: GPL-3.0-only
// Shell that floats the glass pill navigation above every primary route.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../core/focus/remote_key_handler.dart';
import '../design/glass_pill_bar.dart';
import '../design/liquid_glass.dart';
import '../design/theme_tokens.dart';
import '../l10n/app_localizations.dart';

/// Notified when the TV shell becomes the current route again (a detail or
/// player page popped), so the shell can hand focus back to its content.
final RouteObserver<ModalRoute<Object?>> tvRouteObserver =
    RouteObserver<ModalRoute<Object?>>();

/// Lets screens inside `ShellRoute` move focus up to [GlassPillNavBar] and
/// register their primary entry node for `DOWN` traversal from the bar.
class AppShellFocus extends InheritedWidget {
  const AppShellFocus({
    super.key,
    required this.focusNavBar,
    required this.registerContentFocus,
    required this.registerBackHandler,
    required super.child,
  });

  final VoidCallback focusNavBar;
  final void Function(FocusNode? node) registerContentFocus;

  /// Lets the focused tab consume Back. Returning `true` means the screen
  /// handled it (e.g. Discover scrolls to its header) and the shell must not
  /// leave the tab.
  final void Function(bool Function()? handler) registerBackHandler;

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

class _AppShellState extends State<AppShell> with RouteAware {
  final GlassPillNavController _navController = GlassPillNavController();
  final FocusScopeNode _contentScopeNode = FocusScopeNode(
    debugLabel: 'shell-content-scope',
  );
  FocusNode? _contentFocusNode;
  bool Function()? _contentBackHandler;

  DateTime? _lastBackAt;
  bool _showExitHint = false;
  Timer? _exitHintTimer;
  static const Duration _exitWindow = Duration(seconds: 2);

  /// Channel that produced the last *processed* Back.
  ///
  /// One physical Back can be reported twice: as a remote key event handled by
  /// [_onShellKey] and as a platform pop routed through [PopScope]. The second
  /// report of the same press must not count as the second press that quits,
  /// so a report on the other channel is dropped while the first one stands.
  bool? _lastBackWasKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route != null) tvRouteObserver.subscribe(this, route);
  }

  @override
  void dispose() {
    tvRouteObserver.unsubscribe(this);
    _exitHintTimer?.cancel();
    _contentScopeNode.dispose();
    super.dispose();
  }

  /// Back from a detail/player route lands on this shell again. The route that
  /// was pushed took focus with it, and Flutter cannot hand it back to a child
  /// that has since rebuilt, so without this the remote would sit on the root
  /// node and the D-pad would appear dead until the user left the tab.
  @override
  void didPopNext() {
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (!mounted) return;
      _restoreContentFocus();
    });
  }

  void _restoreContentFocus() {
    final FocusNode? target = _contentFocusNode;
    if (target != null && target.context != null && target.canRequestFocus) {
      target.requestFocus();
      if (FocusManager.instance.primaryFocus == target) return;
    }
    if (_contentScopeNode.context != null) _contentScopeNode.requestFocus();
  }

  @override
  void didUpdateWidget(AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Navigating between tabs must never carry over an armed exit window:
    // returning to /home from another tab starts a fresh double-back cycle.
    if (oldWidget.currentPath != widget.currentPath) {
      _lastBackAt = null;
      _resetExitHint();
    }
  }

  void _resetExitHint() {
    _exitHintTimer?.cancel();
    _exitHintTimer = null;
    if (_showExitHint && mounted) {
      setState(() => _showExitHint = false);
    } else {
      _showExitHint = false;
    }
  }

  void _handleShellBack({required bool fromKey}) {
    final lastWasKey = _lastBackWasKey;
    if (lastWasKey != null && lastWasKey != fromKey) {
      // Same physical press on the other channel: the first report wins and
      // the recorded channel stays put, so the next press is still counted.
      return;
    }
    _lastBackWasKey = fromKey;
    // A screen inside the tab gets the first chance to consume Back; Discover
    // uses it to scroll back to its header before the tab is left.
    if (_contentBackHandler?.call() ?? false) return;
    final now = DateTime.now();
    if (widget.currentPath != '/home') {
      _resetExitHint();
      context.go('/home');
      return;
    }
    if (_lastBackAt != null && now.difference(_lastBackAt!) < _exitWindow) {
      _resetExitHint();
      SystemNavigator.pop();
      return;
    }
    _lastBackAt = now;
    _exitHintTimer?.cancel();
    setState(() => _showExitHint = true);
    _exitHintTimer = Timer(_exitWindow, () {
      if (!mounted) return;
      setState(() {
        _showExitHint = false;
        _lastBackAt = null;
      });
    });
  }

  void _focusNavBar() {
    _navController.focusActive();
  }

  void _registerContentFocus(FocusNode? node) {
    _contentFocusNode = node;
  }

  void _registerBackHandler(bool Function()? handler) {
    _contentBackHandler = handler;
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

  // Unhandled Back on the shell (children already had their chance — Flutter
  // dispatches onKeyEvent bottom-up, so a child's Back that refocuses its own
  // card never reaches here).
  KeyEventResult _onShellKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) != RemoteAction.back) {
      return KeyEventResult.ignored;
    }
    _handleShellBack(fromKey: true);
    // Handled so FlutterActivity does not also fire onBackPressed/popRoute.
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        _handleShellBack(fromKey: false);
      },
      child: AppShellFocus(
        focusNavBar: _focusNavBar,
        registerContentFocus: _registerContentFocus,
        registerBackHandler: _registerBackHandler,
        child: Scaffold(
          body: Focus(
            skipTraversal: true,
            canRequestFocus: false,
            onKeyEvent: _onShellKey,
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: Padding(
                    // Reserve the floating bar's band so content never sits
                    // under it.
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
                if (_showExitHint)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 36,
                    child: IgnorePointer(
                      child: ExcludeFocus(
                        child: Center(
                          child: LiquidGlassSurface(
                            key: const ValueKey<String>('shell-exit-hint'),
                            variant: GlassVariant.clear,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(24),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 22,
                              vertical: 12,
                            ),
                            child: Text(
                              AppLocalizations.of(context).backPressAgainToExit,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                                color: RedfruitTokens.of(context).labelPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
