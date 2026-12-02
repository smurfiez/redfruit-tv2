// SPDX-License-Identifier: GPL-3.0-only
// Floating top navigation: one glass stadium of monochrome tabs.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../core/focus/remote_key_handler.dart';
import '../l10n/app_localizations.dart';
import 'liquid_glass.dart';
import 'theme_tokens.dart';

/// One primary navigation destination.
class NavTab {
  const NavTab({required this.path, required this.label, required this.icon});

  final String path;
  final String Function(AppLocalizations l10n) label;
  final IconData icon;
}

/// The five primary tabs, in product order.
final List<NavTab> primaryNavTabs = <NavTab>[
  NavTab(
    path: '/home',
    label: (l10n) => l10n.navHome,
    icon: Icons.home_outlined,
  ),
  NavTab(
    path: '/discover',
    label: (l10n) => l10n.navDiscover,
    icon: Icons.explore_outlined,
  ),
  NavTab(
    path: '/rankings',
    label: (l10n) => l10n.navRankings,
    icon: Icons.leaderboard_outlined,
  ),
  NavTab(
    path: '/search',
    label: (l10n) => l10n.navSearch,
    icon: Icons.search_rounded,
  ),
  NavTab(
    path: '/library',
    label: (l10n) => l10n.navLibrary,
    icon: Icons.bookmark_outline,
  ),
];

/// Controller letting [AppShell] focus whichever tab is currently active.
class GlassPillNavController {
  FocusNode? _activeNode;

  void _attach(FocusNode node) {
    _activeNode = node;
  }

  void _detach(FocusNode node) {
    if (identical(_activeNode, node)) _activeNode = null;
  }

  /// Moves focus directly to the currently active nav pill, if mounted.
  bool focusActiveTab() {
    final node = _activeNode;
    if (node == null || !node.canRequestFocus || node.context == null) {
      return false;
    }
    node.requestFocus();
    return true;
  }

  /// Alias for [focusActiveTab].
  bool focusActive() => focusActiveTab();
}

/// Floating glass bar with the five tabs plus Account / Settings.
class GlassPillNavBar extends StatelessWidget {
  const GlassPillNavBar({
    super.key,
    required this.currentPath,
    this.controller,
    this.onMoveDown,
  });

  final String currentPath;
  final GlassPillNavController? controller;
  final VoidCallback? onMoveDown;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              LiquidGlassSurface(
                borderRadius: const BorderRadius.all(Radius.circular(40)),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (final tab in primaryNavTabs)
                      _NavItem(
                        key: ValueKey<String>('nav-${tab.path.substring(1)}'),
                        label: tab.label(l10n),
                        icon: tab.icon,
                        active: currentPath.startsWith(tab.path),
                        controller: controller,
                        onMoveDown: onMoveDown,
                        onSelect: () => _go(context, tab.path),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              LiquidGlassSurface(
                borderRadius: const BorderRadius.all(Radius.circular(40)),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _NavItem(
                      key: const ValueKey<String>('nav-account'),
                      label: l10n.navAccount,
                      icon: Icons.person_outline,
                      active: currentPath.startsWith('/account'),
                      compact: true,
                      controller: controller,
                      onMoveDown: onMoveDown,
                      onSelect: () => _go(context, '/account'),
                    ),
                    _NavItem(
                      key: const ValueKey<String>('nav-settings'),
                      label: l10n.navSettings,
                      icon: Icons.settings_outlined,
                      active: currentPath.startsWith('/settings'),
                      compact: true,
                      controller: controller,
                      onMoveDown: onMoveDown,
                      onSelect: () => _go(context, '/settings'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _go(BuildContext context, String path) => context.go(path);
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    super.key,
    required this.label,
    required this.icon,
    required this.active,
    required this.onSelect,
    this.controller,
    this.onMoveDown,
    this.compact = false,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onSelect;
  final GlassPillNavController? controller;
  final VoidCallback? onMoveDown;
  final bool compact;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  late final FocusNode _node = FocusNode(debugLabel: 'nav-${widget.label}');
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _syncController();
    if (widget.active) _focusAfterFrame();
  }

  @override
  void didUpdateWidget(_NavItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(_node);
    }
    _syncController();
    if (widget.active && !oldWidget.active) _focusAfterFrame();
  }

  void _syncController() {
    if (widget.active) {
      widget.controller?._attach(_node);
    } else {
      widget.controller?._detach(_node);
    }
  }

  void _focusAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node.requestFocus();
    });
  }

  @override
  void dispose() {
    widget.controller?._detach(_node);
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final foreground = widget.active
        ? tokens.labelPrimary
        : tokens.labelSecondary;

    return Semantics(
      button: true,
      selected: widget.active,
      label: widget.label,
      child: Focus(
        focusNode: _node,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final action = remoteActionFor(event.logicalKey);
          if (action == RemoteAction.activate) {
            widget.onSelect();
            return KeyEventResult.handled;
          }
          if (action == RemoteAction.down && widget.onMoveDown != null) {
            widget.onMoveDown!();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: GestureDetector(
          onTap: widget.onSelect,
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 160),
            margin: const EdgeInsets.symmetric(horizontal: 2),
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 12 : 16,
              vertical: 8,
            ),
            decoration: BoxDecoration(
              color: widget.active ? tokens.bgElevated : Colors.transparent,
              borderRadius: BorderRadius.circular(30),
              border: Border.all(
                color: _focused ? tokens.focusRim : Colors.transparent,
                width: 2,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(widget.icon, size: 20, color: foreground),
                if (!widget.compact) ...<Widget>[
                  const SizedBox(width: 8),
                  Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: foreground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
