// SPDX-License-Identifier: GPL-3.0-only
// Bottom glass action capsule: Continue / Episodes / Favorite / Related.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/focus/remote_key_handler.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../l10n/app_localizations.dart';

/// One capsule button.
///
/// A null [onSelect] marks the action as unavailable: it is dimmed, cannot take
/// focus and never fires, which is how "Related (0)" stays visibly disabled.
class HomeActionButton extends StatefulWidget {
  const HomeActionButton({
    super.key,
    required this.label,
    required this.icon,
    this.onSelect,
    this.onMoveLeft,
    this.onMoveRight,
    this.onExit,
    this.retry = false,
    this.primary = false,
    this.focusNode,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onSelect;

  /// LEFT inside the capsule.
  final VoidCallback? onMoveLeft;

  /// RIGHT inside the capsule.
  final VoidCallback? onMoveRight;

  /// UP or BACK: leave the capsule and return to the hero.
  final VoidCallback? onExit;

  /// Draws the retry glyph next to the label.
  final bool retry;

  /// Accent-filled primary pill.
  final bool primary;

  final FocusNode? focusNode;

  @override
  State<HomeActionButton> createState() => _HomeActionButtonState();
}

class _HomeActionButtonState extends State<HomeActionButton> {
  late final FocusNode _node = widget.focusNode ?? FocusNode();
  late final bool _ownsNode = widget.focusNode == null;
  bool _focused = false;

  @override
  void dispose() {
    if (_ownsNode) _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final action = remoteActionFor(event.logicalKey);
    if (action == null) return KeyEventResult.ignored;
    switch (action) {
      case RemoteAction.left:
        widget.onMoveLeft?.call();
        return KeyEventResult.handled;
      case RemoteAction.right:
        widget.onMoveRight?.call();
        return KeyEventResult.handled;
      case RemoteAction.up:
      case RemoteAction.back:
        widget.onExit?.call();
        return KeyEventResult.handled;
      case RemoteAction.activate:
        widget.onSelect?.call();
        return KeyEventResult.handled;
      case RemoteAction.down:
      case RemoteAction.menu:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final enabled = widget.onSelect != null;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final Color background;
    final Color foreground;
    final Color unfocusedBorder;
    if (widget.primary) {
      if (_focused) {
        background = tokens.accent;
        foreground = tokens.accentOnFill;
      } else {
        // Subtle tinted fill when unfocused so the pill does not steal focus
        // cues from the hero stage while still keeping WCAG AA text contrast.
        background = Color.lerp(
          tokens.bgElevated,
          tokens.accent,
          0.22,
        )!.withValues(alpha: 0.78);
        foreground = tokens.labelPrimary;
      }
      unfocusedBorder = tokens.accent.withValues(alpha: 0.45);
    } else {
      background = tokens.bgElevated.withValues(alpha: _focused ? 0.88 : 0.42);
      foreground = tokens.labelPrimary;
      unfocusedBorder = Colors.transparent;
    }

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: Opacity(
        opacity: enabled ? 1 : 0.42,
        child: Focus(
          focusNode: _node,
          canRequestFocus: enabled,
          onKeyEvent: _onKey,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: GestureDetector(
            onTap: widget.onSelect,
            child: AnimatedScale(
              scale: _focused ? 1.05 : 1.0,
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              child: AnimatedContainer(
                duration: disableAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                margin: const EdgeInsets.symmetric(horizontal: 4),
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
                decoration: BoxDecoration(
                  color: background,
                  borderRadius: BorderRadius.circular(30),
                  border: Border.all(
                    color: _focused ? tokens.focusRim : unfocusedBorder,
                    width: _focused ? 3 : 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      widget.retry ? Icons.refresh_rounded : widget.icon,
                      size: 22,
                      color: foreground,
                    ),
                    const SizedBox(width: 9),
                    Text(
                      widget.label,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: foreground,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The persistent bottom capsule. Keys: `home-action-primary`,
/// `home-action-episodes`, `home-action-favorite`, `home-action-related`.
class HomeActionCapsule extends StatefulWidget {
  const HomeActionCapsule({
    super.key,
    required this.primaryLabel,
    required this.onPrimary,
    required this.onEpisodes,
    required this.favoriteLabel,
    required this.onFavorite,
    required this.favorite,
    required this.relatedLabel,
    required this.onRelated,
    required this.relatedRetry,
    required this.primaryFocusNode,
    this.onExit,
  });

  final String primaryLabel;
  final VoidCallback? onPrimary;
  final VoidCallback? onEpisodes;
  final String favoriteLabel;
  final VoidCallback? onFavorite;
  final bool favorite;
  final String relatedLabel;

  /// `null` disables the related action ("Related (0)").
  final VoidCallback? onRelated;

  /// Shows the retry glyph after a retryable related-works failure.
  final bool relatedRetry;

  final FocusNode primaryFocusNode;

  /// UP / BACK from the capsule: hand focus back to the hero.
  final VoidCallback? onExit;

  @override
  State<HomeActionCapsule> createState() => _HomeActionCapsuleState();
}

class _HomeActionCapsuleState extends State<HomeActionCapsule> {
  static const int _actionCount = 4;

  final List<FocusNode> _nodes = <FocusNode>[
    FocusNode(debugLabel: 'home-action-episodes'),
    FocusNode(debugLabel: 'home-action-favorite'),
    FocusNode(debugLabel: 'home-action-related'),
  ];

  @override
  void dispose() {
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _nodeAt(int index) =>
      index == 0 ? widget.primaryFocusNode : _nodes[index - 1];

  bool _enabled(int index) {
    switch (index) {
      case 0:
        return widget.onPrimary != null;
      case 1:
        return widget.onEpisodes != null;
      case 2:
        return widget.onFavorite != null;
      case 3:
        return widget.onRelated != null;
    }
    return false;
  }

  void _move(int from, int delta) {
    var index = from + delta;
    while (index >= 0 && index < _actionCount) {
      if (_enabled(index)) {
        _nodeAt(index).requestFocus();
        return;
      }
      index += delta;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    final labels = <String>[
      widget.primaryLabel,
      l10n.actionEpisodes,
      widget.favoriteLabel,
      widget.relatedLabel,
    ];
    final icons = <IconData>[
      Icons.play_arrow_rounded,
      Icons.video_library_outlined,
      widget.favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      Icons.movie_filter_outlined,
    ];
    final selections = <VoidCallback?>[
      widget.onPrimary,
      widget.onEpisodes,
      widget.onFavorite,
      widget.onRelated,
    ];
    const keys = <String>[
      'home-action-primary',
      'home-action-episodes',
      'home-action-favorite',
      'home-action-related',
    ];

    return LiquidGlassSurface(
      variant: GlassVariant.clear,
      borderRadius: const BorderRadius.all(Radius.circular(38)),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (var index = 0; index < _actionCount; index++)
            HomeActionButton(
              key: ValueKey<String>(keys[index]),
              label: labels[index],
              icon: icons[index],
              onSelect: selections[index],
              primary: index == 0,
              retry: index == 3 && widget.relatedRetry,
              focusNode: _nodeAt(index),
              onMoveLeft: () => _move(index, -1),
              onMoveRight: () => _move(index, 1),
              onExit: widget.onExit,
            ),
        ],
      ),
    );
  }
}
