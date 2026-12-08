// SPDX-License-Identifier: GPL-3.0-only
// Grouped episode selector, shared by Detail and the fullscreen player, plus the
// focusable pill primitives every detail surface reuses.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../design/theme_tokens.dart';
import '../../l10n/app_localizations.dart';

/// Episodes per group pill, exactly like the reference client.
const int kEpisodeGroupSize = 20;

/// Columns in the episode tile grid.
const int kEpisodeGridColumns = 10;

/// A focusable 10-foot pill button: rim on focus, `OK` and tap both activate.
class DetailPill extends StatefulWidget {
  const DetailPill({
    super.key,
    required this.label,
    required this.onActivate,
    this.icon,
    this.accent = false,
    this.autofocus = false,
    this.focusNode,
    this.compact = false,
  });

  final String label;
  final VoidCallback onActivate;
  final IconData? icon;
  final bool accent;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool compact;

  @override
  State<DetailPill> createState() => _DetailPillState();
}

class _DetailPillState extends State<DetailPill> {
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
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onActivate();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final background = widget.accent ? tokens.accent : tokens.bgElevated;
    final foreground = widget.accent ? tokens.accentOnFill : tokens.labelPrimary;

    return Semantics(
      button: true,
      label: widget.label,
      child: Focus(
        focusNode: _node,
        autofocus: widget.autofocus,
        onKeyEvent: _onKey,
        onFocusChange: (focused) {
          setState(() => _focused = focused);
          if (focused) ensureFocusVisible(context);
        },
        child: GestureDetector(
          onTap: widget.onActivate,
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 150),
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 12 : 16,
              vertical: widget.compact ? 7 : 10,
            ),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: _focused ? tokens.focusRim : tokens.separator,
                width: _focused ? 2 : 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (widget.icon != null) ...<Widget>[
                  Icon(
                    widget.icon,
                    size: widget.compact ? 16 : 20,
                    color: foreground,
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: widget.compact
                        ? RedfruitTokens.tvLabelMedium
                        : RedfruitTokens.tvLabelLarge,
                    fontWeight: FontWeight.w500,
                    color: foreground,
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

/// A non-interactive metadata pill (status, episode count, tags).
class DetailMetaPill extends StatelessWidget {
  const DetailMetaPill({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.bgGrouped,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w400,
            color: tokens.labelSecondary,
          ),
        ),
      ),
    );
  }
}

/// Grouped episode selector: 20-episode group pills over a 10-column tile grid.
///
/// The fullscreen player embeds the same widget with [showJumpToEpisode] off and
/// its own [onEpisodeSelected], which is the reference client's exact rule.
class EpisodeGrid extends StatefulWidget {
  const EpisodeGrid({
    super.key,
    required this.seriesId,
    required this.episodes,
    this.resumeEpisodeId,
    this.resumeEpisodeNumber,
    this.resumePositionMs = 0,
    this.showJumpToEpisode = true,
    this.onEpisodeSelected,
  });

  final String seriesId;
  final List<EpisodeRefDto> episodes;
  final String? resumeEpisodeId;
  final int? resumeEpisodeNumber;
  final int resumePositionMs;
  final bool showJumpToEpisode;
  final ValueChanged<EpisodeRefDto>? onEpisodeSelected;

  @override
  State<EpisodeGrid> createState() => _EpisodeGridState();
}

class _EpisodeGridState extends State<EpisodeGrid> {
  /// 1-based start of the group currently shown.
  late int _groupStart = _initialGroupStart();

  @override
  void didUpdateWidget(EpisodeGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resumeEpisodeNumber != widget.resumeEpisodeNumber ||
        oldWidget.episodes.length != widget.episodes.length) {
      _groupStart = _initialGroupStart();
    }
  }

  int _initialGroupStart() {
    final number = widget.resumeEpisodeNumber;
    if (number == null) return 1;
    final index = widget.episodes.indexWhere(
      (EpisodeRefDto episode) => episode.number == number,
    );
    if (index < 0) return 1;
    return (index ~/ kEpisodeGroupSize) * kEpisodeGroupSize + 1;
  }

  List<int> get _groupStarts {
    final starts = <int>[];
    for (var start = 1; start <= widget.episodes.length; start += kEpisodeGroupSize) {
      starts.add(start);
    }
    if (starts.isEmpty) starts.add(1);
    return starts;
  }

  String _groupLabel(int start) {
    final end = math.min(start + kEpisodeGroupSize - 1, widget.episodes.length);
    return '$start\u2013$end';
  }

  List<EpisodeRefDto> get _visibleEpisodes {
    final offset = _groupStart - 1;
    if (offset < 0 || offset >= widget.episodes.length) {
      return const <EpisodeRefDto>[];
    }
    final end = math.min(offset + kEpisodeGroupSize, widget.episodes.length);
    return widget.episodes.sublist(offset, end);
  }

  bool _isResume(EpisodeRefDto episode) {
    if (widget.resumeEpisodeId != null &&
        episode.id == widget.resumeEpisodeId) {
      return true;
    }
    return widget.resumeEpisodeNumber != null &&
        episode.number == widget.resumeEpisodeNumber;
  }

  bool _isWatched(EpisodeRefDto episode) {
    final resume = widget.resumeEpisodeNumber;
    if (resume == null) return false;
    return episode.number < resume;
  }

  void _select(EpisodeRefDto episode) {
    final override = widget.onEpisodeSelected;
    if (override != null) {
      override(episode);
      return;
    }
    final suffix = _isResume(episode) ? '?startMs=${widget.resumePositionMs}' : '';
    context.push('/player/${widget.seriesId}/${episode.id}$suffix');
  }

  Future<void> _promptJump() async {
    if (widget.episodes.isEmpty) return;
    final target = await showDialog<int>(
      context: context,
      builder: (BuildContext dialogContext) => _JumpToEpisodeDialog(
        total: widget.episodes.length,
      ),
    );
    if (!mounted || target == null) return;
    final episode = _episodeForNumber(target);
    if (episode == null) return;
    _select(episode);
  }

  EpisodeRefDto? _episodeForNumber(int number) {
    for (final episode in widget.episodes) {
      if (episode.number == number) return episode;
    }
    final index = number - 1;
    if (index >= 0 && index < widget.episodes.length) {
      return widget.episodes[index];
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final visible = _visibleEpisodes;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (final start in _groupStarts)
              DetailPill(
                key: ValueKey<String>('detail-episode-group-$start'),
                label: _groupLabel(start),
                accent: start == _groupStart,
                compact: true,
                onActivate: () => setState(() => _groupStart = start),
              ),
            if (widget.showJumpToEpisode && widget.episodes.isNotEmpty)
              DetailPill(
                key: const ValueKey<String>('detail-jump-to-episode'),
                label: l10n.actionJumpToEpisode,
                icon: Icons.pin_drop_outlined,
                compact: true,
                onActivate: _promptJump,
              ),
          ],
        ),
        const SizedBox(height: 10),
        _buildTileGrid(visible),
      ],
    );
  }

  Widget _buildTileGrid(List<EpisodeRefDto> tiles) {
    final rows = <Widget>[];
    for (var start = 0; start < tiles.length; start += kEpisodeGridColumns) {
      final end = math.min(start + kEpisodeGridColumns, tiles.length);
      rows.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            children: <Widget>[
              for (var column = 0; column < kEpisodeGridColumns; column++)
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: column == kEpisodeGridColumns - 1 ? 0 : 10,
                    ),
                    child: column < end - start
                        ? RepaintBoundary(
                            child: _EpisodeTile(
                              key: ValueKey<String>(
                                'detail-episode-${tiles[start + column].number}',
                              ),
                              episode: tiles[start + column],
                              resume: _isResume(tiles[start + column]),
                              watched: _isWatched(tiles[start + column]),
                              onActivate: () =>
                                  _select(tiles[start + column]),
                            ),
                          )
                        : const SizedBox(height: 54),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }
}

class _EpisodeTile extends StatefulWidget {
  const _EpisodeTile({
    super.key,
    required this.episode,
    required this.resume,
    required this.watched,
    required this.onActivate,
  });

  final EpisodeRefDto episode;
  final bool resume;
  final bool watched;
  final VoidCallback onActivate;

  @override
  State<_EpisodeTile> createState() => _EpisodeTileState();
}

class _EpisodeTileState extends State<_EpisodeTile> {
  final FocusNode _node = FocusNode(debugLabel: 'episode-tile');
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onActivate();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final baseColor =
        widget.resume ? tokens.accent.withValues(alpha: 0.22) : tokens.bgGrouped;
    final borderColor = _focused
        ? tokens.focusRim
        : (widget.resume ? tokens.accent : Colors.transparent);

    return Semantics(
      button: true,
      selected: widget.resume,
      label: widget.episode.title,
      child: Focus(
        focusNode: _node,
        onKeyEvent: _onKey,
        onFocusChange: (focused) {
          setState(() => _focused = focused);
          if (focused) ensureFocusVisible(context);
        },
        child: GestureDetector(
          onTap: widget.onActivate,
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 140),
            height: 54,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: baseColor,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: borderColor, width: _focused ? 2 : 1),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                Text(
                  '${widget.episode.number}',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight:
                        widget.resume ? FontWeight.w600 : FontWeight.w500,
                    color: widget.resume ? tokens.accent : tokens.labelPrimary,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
                if (widget.watched)
                  Positioned(
                    bottom: 7,
                    child: Container(
                      width: 4,
                      height: 4,
                      decoration: BoxDecoration(
                        color: tokens.labelTertiary,
                        shape: BoxShape.circle,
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

/// Inline numeric prompt: digits on the D-pad, a keypad for remotes, and clamp.
class _JumpToEpisodeDialog extends StatefulWidget {
  const _JumpToEpisodeDialog({required this.total});

  final int total;

  @override
  State<_JumpToEpisodeDialog> createState() => _JumpToEpisodeDialogState();
}

class _JumpToEpisodeDialogState extends State<_JumpToEpisodeDialog> {
  static const List<LogicalKeyboardKey> _digitKeys = <LogicalKeyboardKey>[
    LogicalKeyboardKey.digit0,
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  static const List<LogicalKeyboardKey> _numpadKeys = <LogicalKeyboardKey>[
    LogicalKeyboardKey.numpad0,
    LogicalKeyboardKey.numpad1,
    LogicalKeyboardKey.numpad2,
    LogicalKeyboardKey.numpad3,
    LogicalKeyboardKey.numpad4,
    LogicalKeyboardKey.numpad5,
    LogicalKeyboardKey.numpad6,
    LogicalKeyboardKey.numpad7,
    LogicalKeyboardKey.numpad8,
    LogicalKeyboardKey.numpad9,
  ];

  final FocusNode _padNode = FocusNode(debugLabel: 'jump-pad');
  String _digits = '';

  @override
  void dispose() {
    _padNode.dispose();
    super.dispose();
  }

  void _append(int digit) {
    if (_digits.length >= 4) return;
    setState(() => _digits = '$_digits$digit');
  }

  void _backspace() {
    if (_digits.isEmpty) return;
    setState(() => _digits = _digits.substring(0, _digits.length - 1));
  }

  void _confirm() {
    final parsed = int.tryParse(_digits);
    if (parsed == null) return;
    Navigator.of(context).pop(parsed.clamp(1, widget.total));
  }

  int? _digitFor(KeyEvent event) {
    final character = event.character;
    if (character != null && character.length == 1) {
      final code = character.codeUnitAt(0);
      if (code >= 0x30 && code <= 0x39) return code - 0x30;
    }
    final logical = event.logicalKey;
    final digit = _digitKeys.indexOf(logical);
    if (digit >= 0) return digit;
    final numpad = _numpadKeys.indexOf(logical);
    if (numpad >= 0) return numpad;
    return null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final action = remoteActionFor(event.logicalKey, textInput: true);
    if (action == RemoteAction.activate) {
      _confirm();
      return KeyEventResult.handled;
    }
    if (action == RemoteAction.back ||
        event.logicalKey == LogicalKeyboardKey.backspace) {
      if (_digits.isEmpty) {
        Navigator.of(context).pop();
      } else {
        _backspace();
      }
      return KeyEventResult.handled;
    }
    final digit = _digitFor(event);
    if (digit != null) {
      _append(digit);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final display = _digits.isEmpty ? '\u2013' : _digits;

    return Dialog(
      key: const ValueKey<String>('detail-jump-dialog'),
      backgroundColor: tokens.bgElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
          child: Focus(
            focusNode: _padNode,
            autofocus: true,
            onKeyEvent: _onKey,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          l10n.actionJumpToEpisode,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                            color: tokens.labelPrimary,
                          ),
                        ),
                      ),
                      DetailPill(
                        key: const ValueKey<String>('detail-jump-cancel'),
                        label: l10n.commonCancel,
                        compact: true,
                        onActivate: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: tokens.bgGrouped,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Column(
                        children: <Widget>[
                          Text(
                            display,
                            style: TextStyle(
                              fontSize: 34,
                              fontWeight: FontWeight.w600,
                              color: tokens.labelPrimary,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          Text(
                            l10n.detailTotalEpisodes(widget.total),
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.labelTertiary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _keypadRow(<Widget>[
                    _digitKey(1),
                    _digitKey(2),
                    _digitKey(3),
                  ]),
                  _keypadRow(<Widget>[
                    _digitKey(4),
                    _digitKey(5),
                    _digitKey(6),
                  ]),
                  _keypadRow(<Widget>[
                    _digitKey(7),
                    _digitKey(8),
                    _digitKey(9),
                  ]),
                  _keypadRow(<Widget>[
                    _digitKey(0),
                    _PadKey(
                      key: const ValueKey<String>('detail-jump-backspace'),
                      label: l10n.searchBackspace,
                      icon: Icons.backspace_outlined,
                      onActivate: _backspace,
                    ),
                    _PadKey(
                      key: const ValueKey<String>('detail-jump-confirm'),
                      label: l10n.commonConfirm,
                      icon: Icons.check_rounded,
                      accent: true,
                      onActivate: _confirm,
                    ),
                  ]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _digitKey(int digit) {
    return _PadKey(
      key: ValueKey<String>('detail-jump-digit-$digit'),
      label: '$digit',
      onActivate: () => _append(digit),
    );
  }

  Widget _keypadRow(List<Widget> cells) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: <Widget>[
          for (var index = 0; index < cells.length; index++)
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  right: index == cells.length - 1 ? 0 : 6,
                ),
                child: cells[index],
              ),
            ),
        ],
      ),
    );
  }
}

class _PadKey extends StatefulWidget {
  const _PadKey({
    super.key,
    required this.label,
    required this.onActivate,
    this.icon,
    this.accent = false,
  });

  final String label;
  final VoidCallback onActivate;
  final IconData? icon;
  final bool accent;

  @override
  State<_PadKey> createState() => _PadKeyState();
}

class _PadKeyState extends State<_PadKey> {
  final FocusNode _node = FocusNode(debugLabel: 'jump-pad-key');
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final background = widget.accent ? tokens.accent : tokens.bgBase;
    final foreground = widget.accent ? tokens.accentOnFill : tokens.labelPrimary;

    return Focus(
      focusNode: _node,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
          widget.onActivate();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: widget.onActivate,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 120),
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: _focused ? 2 : 1,
            ),
          ),
          child: widget.icon == null
              ? Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w500,
                    color: foreground,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                )
              : Icon(widget.icon, size: 20, color: foreground),
        ),
      ),
    );
  }
}
