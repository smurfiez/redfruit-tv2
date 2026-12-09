// SPDX-License-Identifier: GPL-3.0-only
// Right-edge glass drawer: comments, danmaku settings, playback settings and
// the franchise's related seasons.

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../core/player/player_controller.dart';
import '../../data/settings_store.dart' as store;
import '../../design/liquid_glass.dart';
import '../../design/proxy_image.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import 'player_viewmodel.dart';

/// Drawer pane titles that have no catalog entry yet.
const String _minutesSuffix = 'min';

/// The drawer that hosts comments, danmaku tuning and every playback setting.
/// D-pad traversal is trapped inside via the injected [focusScopeNode].
class PlayerDrawer extends ConsumerStatefulWidget {
  const PlayerDrawer({
    super.key,
    required this.viewModel,
    required this.tab,
    this.focusScopeNode,
    this.onSwitchTab,
    this.onSelectRelated,
  });

  final PlayerViewModel viewModel;
  final PlayerDrawerTab tab;

  /// Scope that traps focus inside the drawer while it is open.
  final FocusScopeNode? focusScopeNode;

  /// Switches drawer tabs from the tab pills; defaults to
  /// [PlayerViewModel.openDrawer].
  final ValueChanged<PlayerDrawerTab>? onSwitchTab;

  /// Opens the chosen franchise sibling; `null` leaves the cards inert.
  final ValueChanged<RelatedWorkDto>? onSelectRelated;

  @override
  ConsumerState<PlayerDrawer> createState() => _PlayerDrawerState();
}

class _PlayerDrawerState extends ConsumerState<PlayerDrawer> {
  List<CommentDto> _comments = const <CommentDto>[];
  String? _cursor;
  bool _atEnd = false;
  bool _loading = false;
  Object? _error;

  List<RelatedWorkDto> _related = const <RelatedWorkDto>[];
  bool _relatedLoading = false;
  Object? _relatedError;
  String? _relatedSeriesId;
  int _relatedGeneration = 0;

  FocusScopeNode? _ownedScopeNode;
  final FocusNode _relatedRetryNode = FocusNode(
    debugLabel: 'player-related-retry',
  );
  final Map<PlayerDrawerTab, FocusNode> _tabNodes =
      <PlayerDrawerTab, FocusNode>{
        for (final PlayerDrawerTab tab in PlayerDrawerTab.values)
          tab: FocusNode(debugLabel: 'player-drawer-tab-${tab.name}'),
      };

  FocusScopeNode get _scopeNode =>
      widget.focusScopeNode ??
      (_ownedScopeNode ??= FocusScopeNode(debugLabel: 'player-drawer-scope'));

  @override
  void initState() {
    super.initState();
    if (widget.tab == PlayerDrawerTab.comments) _loadComments();
    if (widget.tab == PlayerDrawerTab.related) unawaited(_loadRelated());
  }

  @override
  void didUpdateWidget(covariant PlayerDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tab != oldWidget.tab) {
      // Keep focus on the active tab pill when the tab changes underneath an
      // open drawer.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _tabNodes[widget.tab]?.requestFocus();
      });
    }
    final episodeChanged =
        widget.viewModel.state.episodeId != oldWidget.viewModel.state.episodeId;
    if (widget.tab == PlayerDrawerTab.comments &&
        (oldWidget.tab != PlayerDrawerTab.comments || episodeChanged)) {
      _loadComments(reset: true);
    }
    final seriesChanged = widget.viewModel.state.seriesId != _relatedSeriesId;
    if (widget.tab == PlayerDrawerTab.related &&
        (oldWidget.tab != PlayerDrawerTab.related || seriesChanged)) {
      unawaited(_loadRelated());
    }
  }

  @override
  void dispose() {
    for (final FocusNode node in _tabNodes.values) {
      node.dispose();
    }
    _relatedRetryNode.dispose();
    _ownedScopeNode?.dispose();
    super.dispose();
  }

  /// Keeps D-pad focus from escaping the right-edge drawer: when traversal in
  /// a direction finds no node inside the drawer, the press is swallowed.
  KeyEventResult _onScopeKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final TraversalDirection? direction = switch (remoteActionFor(
      event.logicalKey,
    )) {
      RemoteAction.left => TraversalDirection.left,
      RemoteAction.right => TraversalDirection.right,
      RemoteAction.up => TraversalDirection.up,
      RemoteAction.down => TraversalDirection.down,
      _ => null,
    };
    if (direction == null) return KeyEventResult.ignored;
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || !focus.ancestors.contains(node)) {
      return KeyEventResult.ignored;
    }
    // `focusInDirection` already moved focus on success, so the event must be
    // consumed either way: returning `ignored` here would bubble up to the
    // MaterialApp shortcuts and traverse a SECOND time (one press, two moves),
    // and a `false` return (no in-drawer neighbour) must be swallowed so focus
    // never escapes the right-edge drawer to the HUD behind it.
    focus.focusInDirection(direction);
    return KeyEventResult.handled;
  }

  void _switchTab(PlayerDrawerTab tab) {
    if (tab == widget.tab) return;
    final callback = widget.onSwitchTab;
    if (callback != null) {
      callback(tab);
    } else {
      widget.viewModel.openDrawer(tab);
    }
  }

  Future<void> _loadComments({bool reset = false}) async {
    if (_loading) return;
    if (reset) {
      _comments = const <CommentDto>[];
      _cursor = null;
      _atEnd = false;
      _error = null;
    }
    if (_atEnd) return;
    setState(() => _loading = true);
    try {
      final CommentPageDto page = await ref
          .read(bridgeProvider)
          .comments(
            seriesId: widget.viewModel.state.seriesId,
            episodeId: widget.viewModel.state.episodeId,
            cursor: _cursor,
          );
      if (!mounted) return;
      setState(() {
        _comments = <CommentDto>[..._comments, ...page.comments];
        _cursor = page.nextCursor;
        _atEnd = page.atEnd;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _update(store.AppSettings Function(store.AppSettings) change) =>
      ref.read(store.settingsProvider.notifier).update(change);

  // -------------------------------------------------------------------------
  // Related works
  // -------------------------------------------------------------------------

  /// Lazily loads the franchise siblings for the series in the player.
  ///
  /// Idempotent per series: the parent rebuilds on every player snapshot, so an
  /// unguarded trigger would refetch in a loop; after a failure the retry
  /// button is the only way back in.
  Future<void> _loadRelated({bool force = false}) async {
    final seriesId = widget.viewModel.state.seriesId;
    if (!force && _relatedSeriesId == seriesId) return;
    final generation = ++_relatedGeneration;
    setState(() {
      _relatedSeriesId = seriesId;
      _relatedLoading = true;
      _relatedError = null;
    });
    try {
      final works = await ref
          .read(bridgeProvider)
          .relatedWorks(seriesId: seriesId);
      if (!mounted || generation != _relatedGeneration) return;
      final sorted = List<RelatedWorkDto>.of(works)
        ..sort((RelatedWorkDto a, RelatedWorkDto b) {
          final left = a.seasonNumber ?? (1 << 30);
          final right = b.seasonNumber ?? (1 << 30);
          return left.compareTo(right);
        });
      setState(() {
        _related = sorted;
        _relatedLoading = false;
        _relatedError = null;
      });
    } catch (error) {
      if (!mounted ||
          generation != _relatedGeneration ||
          widget.viewModel.state.seriesId != seriesId) {
        return;
      }
      setState(() {
        _relatedError = error;
        _relatedLoading = false;
      });
      if (_related.isEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _relatedRetryNode.canRequestFocus) {
            _relatedRetryNode.requestFocus();
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final settings = ref.watch(store.settingsProvider);
    final state = widget.viewModel.state;

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 24, 24, 24),
      child: SizedBox(
        width: 460,
        child: FocusScope(
          node: _scopeNode,
          autofocus: true,
          onKeyEvent: _onScopeKey,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: LiquidGlassSurface(
              key: const ValueKey<String>('player-drawer'),
              variant: GlassVariant.clear,
              borderRadius: const BorderRadius.horizontal(
                left: Radius.circular(28),
                right: Radius.circular(28),
              ),
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          switch (widget.tab) {
                            PlayerDrawerTab.comments => l10n.playerComments,
                            PlayerDrawerTab.danmaku =>
                              l10n.playerDanmakuSettings,
                            PlayerDrawerTab.settings => l10n.playerMoreSettings,
                            PlayerDrawerTab.related =>
                              l10n.actionRelatedSeasons,
                          },
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                            color: tokens.labelPrimary,
                          ),
                        ),
                      ),
                      _SmallButton(
                        key: const ValueKey<String>('player-drawer-close'),
                        icon: Icons.close_rounded,
                        label: l10n.commonClose,
                        onSelect: widget.viewModel.closeDrawer,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _TabSwitcher(
                    tab: widget.tab,
                    tokens: tokens,
                    l10n: l10n,
                    nodes: _tabNodes,
                    onSwitch: _switchTab,
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          ...switch (widget.tab) {
                            PlayerDrawerTab.comments => _commentsSection(
                              l10n,
                              tokens,
                            ),
                            PlayerDrawerTab.danmaku => _danmakuSection(
                              l10n,
                              tokens,
                              settings,
                            ),
                            PlayerDrawerTab.settings => _settingsSection(
                              l10n,
                              tokens,
                              settings,
                              state,
                            ),
                            PlayerDrawerTab.related => _relatedSection(
                              l10n,
                              tokens,
                            ),
                          },
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Comments
  // -------------------------------------------------------------------------

  List<Widget> _commentsSection(AppLocalizations l10n, RedfruitTokens tokens) {
    final children = <Widget>[];
    if (_comments.isEmpty && !_loading) {
      children.add(
        Text(
          _error == null ? l10n.commonEmpty : '${_error!}',
          style: TextStyle(
            fontSize: RedfruitTokens.tvBodyMedium,
            color: tokens.labelSecondary,
          ),
        ),
      );
    }
    for (final comment in _comments) {
      children.add(
        _CommentCard(
          key: ValueKey<String>('player-comment-${comment.id}'),
          userName: comment.userName,
          text: comment.text,
          likes: comment.likes,
          tokens: tokens,
        ),
      );
    }
    if (_loading) {
      children.add(
        Text(
          l10n.commonLoading,
          style: TextStyle(
            fontSize: RedfruitTokens.tvBodySmall,
            color: tokens.labelTertiary,
          ),
        ),
      );
    } else if (!_atEnd) {
      children.add(
        _SmallButton(
          key: const ValueKey<String>('player-comments-more'),
          icon: Icons.expand_more_rounded,
          label: l10n.commonLoadMore,
          onSelect: () => _loadComments(),
        ),
      );
    }
    return children;
  }

  // -------------------------------------------------------------------------
  // Danmaku
  // -------------------------------------------------------------------------

  List<Widget> _danmakuSection(
    AppLocalizations l10n,
    RedfruitTokens tokens,
    store.AppSettings settings,
  ) {
    return <Widget>[
      _ToggleRow(
        key: const ValueKey<String>('player-danmaku-enabled'),
        label: l10n.settingsDanmaku,
        value: settings.danmakuEnabled,
        tokens: tokens,
        l10n: l10n,
        onChanged: (bool value) => widget.viewModel.setDanmakuEnabled(value),
      ),
      const SizedBox(height: 18),
      _PillGroup<double>(
        keyPrefix: 'player-danmaku-opacity',
        label: l10n.playerDanmakuOpacity,
        tokens: tokens,
        value: settings.danmakuOpacity,
        options: const <double>[0.4, 0.6, 0.8, 1.0],
        labelBuilder: (double value) => '${(value * 100).round()}%',
        onSelected: (double value) =>
            _update((store.AppSettings s) => s.copyWith(danmakuOpacity: value)),
      ),
      const SizedBox(height: 18),
      _PillGroup<double>(
        keyPrefix: 'player-danmaku-font',
        label: l10n.playerDanmakuFontScale,
        tokens: tokens,
        value: settings.danmakuFontScale,
        options: const <double>[0.8, 1.0, 1.2, 1.4],
        labelBuilder: (double value) => value.toStringAsFixed(1),
        onSelected: (double value) => _update(
          (store.AppSettings s) => s.copyWith(danmakuFontScale: value),
        ),
      ),
      const SizedBox(height: 18),
      _PillGroup<int>(
        keyPrefix: 'player-danmaku-lanes',
        label: l10n.playerDanmakuLanes,
        tokens: tokens,
        value: settings.danmakuMaxLanes,
        options: const <int>[2, 3, 4, 5, 6],
        labelBuilder: (int value) => '$value',
        onSelected: (int value) => _update(
          (store.AppSettings s) => s.copyWith(danmakuMaxLanes: value),
        ),
      ),
    ];
  }

  // -------------------------------------------------------------------------
  // Playback settings
  // -------------------------------------------------------------------------

  List<Widget> _settingsSection(
    AppLocalizations l10n,
    RedfruitTokens tokens,
    store.AppSettings settings,
    PlayerViewState state,
  ) {
    return <Widget>[
      _PillGroup<double>(
        keyPrefix: 'player-speed',
        label: l10n.playerSpeed,
        tokens: tokens,
        value: state.speed,
        options: const <double>[0.75, 1.0, 1.25, 1.5, 2.0],
        labelBuilder: (double value) => '${value}x',
        onSelected: widget.viewModel.setSpeed,
      ),
      const SizedBox(height: 18),
      _PillGroup<int>(
        keyPrefix: 'player-quality',
        label: l10n.playerQuality,
        tokens: tokens,
        value: state.quality,
        options: const <int>[0, 480, 720, 1080],
        labelBuilder: (int value) => value == 0 ? 'AUTO' : '${value}P',
        onSelected: widget.viewModel.switchQuality,
      ),
      const SizedBox(height: 18),
      _PillGroup<int>(
        keyPrefix: 'player-rotation',
        label: l10n.playerRotation,
        tokens: tokens,
        value: state.rotation,
        options: const <int>[0, 90, 180, 270],
        labelBuilder: (int value) => '$value°',
        onSelected: widget.viewModel.rotate,
      ),
      const SizedBox(height: 18),
      _PillGroup<AspectMode>(
        keyPrefix: 'player-aspect',
        label: l10n.playerAspect,
        tokens: tokens,
        value: state.aspect,
        options: AspectMode.values,
        labelBuilder: (AspectMode value) => value.name.toUpperCase(),
        onSelected: widget.viewModel.setAspect,
      ),
      if (defaultTargetPlatform != TargetPlatform.iOS) ...<Widget>[
        const SizedBox(height: 18),
        _PillGroup<PlayerBackend>(
          keyPrefix: 'player-backend',
          label: l10n.settingsPlayerBackend,
          tokens: tokens,
          value: settings.playerBackend,
          options: PlayerBackend.values,
          labelBuilder: (PlayerBackend value) => switch (value) {
            PlayerBackend.exo => l10n.playerBackendExo,
            PlayerBackend.mpv => l10n.playerBackendMpv,
          },
          keyBuilder: (PlayerBackend value) => value.name,
          onSelected: (PlayerBackend value) =>
              unawaited(widget.viewModel.setPlayerBackend(value)),
        ),
        const SizedBox(height: 18),
        _PillGroup<DecodeMode>(
          keyPrefix: 'player-decode-mode',
          label: l10n.settingsDecodeMode,
          tokens: tokens,
          value: settings.decodeMode,
          options: DecodeMode.values,
          labelBuilder: (DecodeMode value) => switch (value) {
            DecodeMode.auto => l10n.decodeModeAuto,
            DecodeMode.hardware => l10n.decodeModeHardware,
            DecodeMode.software => l10n.decodeModeSoftware,
          },
          keyBuilder: (DecodeMode value) => value.name,
          onSelected: (DecodeMode value) =>
              unawaited(widget.viewModel.setDecodeMode(value)),
        ),
        if (state.snapshot.decoderName != null &&
            state.snapshot.decoderName!.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            '${l10n.playerActiveDecoder}: ${state.snapshot.decoderName!}',
            key: const ValueKey<String>('player-active-decoder'),
            style: TextStyle(
              fontSize: RedfruitTokens.tvBodySmall,
              fontWeight: FontWeight.w400,
              color: tokens.labelTertiary,
            ),
          ),
        ],
      ],
      const SizedBox(height: 18),
      _ToggleRow(
        key: const ValueKey<String>('player-toggle-downgrade'),
        label: l10n.playerAutoDowngrade,
        value: settings.autoDowngradeQuality,
        tokens: tokens,
        l10n: l10n,
        onChanged: (bool value) => _update(
          (store.AppSettings s) => s.copyWith(autoDowngradeQuality: value),
        ),
      ),
      const SizedBox(height: 10),
      _ToggleRow(
        key: const ValueKey<String>('player-toggle-strip'),
        label: l10n.playerPersistentProgress,
        value: settings.persistentProgressStrip,
        tokens: tokens,
        l10n: l10n,
        onChanged: (bool value) => _update(
          (store.AppSettings s) => s.copyWith(persistentProgressStrip: value),
        ),
      ),
      const SizedBox(height: 10),
      _ToggleRow(
        key: const ValueKey<String>('player-toggle-cross-season'),
        label: l10n.playerCrossSeason,
        value: settings.crossSeasonAutoPlay,
        tokens: tokens,
        l10n: l10n,
        onChanged: (bool value) => _update(
          (store.AppSettings s) => s.copyWith(crossSeasonAutoPlay: value),
        ),
      ),
      const SizedBox(height: 18),
      _PillGroup<SleepTimerOption>(
        keyPrefix: 'player-sleep',
        label: l10n.playerSleepTimer,
        tokens: tokens,
        value: state.sleepTimer,
        options: SleepTimerOption.values,
        labelBuilder: (SleepTimerOption value) => switch (value) {
          SleepTimerOption.off => l10n.playerSleepOff,
          SleepTimerOption.minutes15 => '15 $_minutesSuffix',
          SleepTimerOption.minutes30 => '30 $_minutesSuffix',
          SleepTimerOption.minutes60 => '60 $_minutesSuffix',
          SleepTimerOption.endOfEpisode => _episodeEndLabel,
        },
        keyBuilder: (SleepTimerOption value) => switch (value) {
          SleepTimerOption.off => 'off',
          SleepTimerOption.minutes15 => '15',
          SleepTimerOption.minutes30 => '30',
          SleepTimerOption.minutes60 => '60',
          SleepTimerOption.endOfEpisode => 'end',
        },
        onSelected: widget.viewModel.setSleepTimer,
      ),
    ];
  }

  // -------------------------------------------------------------------------
  // Related works
  // -------------------------------------------------------------------------

  List<Widget> _relatedSection(AppLocalizations l10n, RedfruitTokens tokens) {
    if (_relatedLoading) {
      return <Widget>[
        Text(
          l10n.commonLoading,
          style: TextStyle(
            fontSize: RedfruitTokens.tvBodySmall,
            color: tokens.labelSecondary,
          ),
        ),
      ];
    }
    if (_relatedError != null) {
      return <Widget>[
        Text(
          l10n.errorTitle,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: tokens.labelPrimary,
          ),
        ),
        const SizedBox(height: 10),
        _SmallButton(
          key: const ValueKey<String>('player-related-retry'),
          focusNode: _relatedRetryNode,
          icon: Icons.refresh_rounded,
          label: l10n.errorRetry,
          onSelect: () => _loadRelated(force: true),
        ),
      ];
    }
    if (_related.isEmpty) {
      return <Widget>[
        Text(
          l10n.commonEmpty,
          style: TextStyle(
            fontSize: RedfruitTokens.tvBodyMedium,
            color: tokens.labelSecondary,
          ),
        ),
      ];
    }
    return <Widget>[
      for (final RelatedWorkDto work in _related)
        _RelatedCard(
          key: ValueKey<String>('player-related-${work.series.id}'),
          work: work,
          onSelect: () => widget.onSelectRelated?.call(work),
        ),
    ];
  }
}

/// Sleep-timer choice with no catalog entry.
const String _episodeEndLabel = 'End of episode';

/// The tab switcher at the top of the drawer: settings / danmaku / comments /
/// related.
class _TabSwitcher extends StatelessWidget {
  const _TabSwitcher({
    required this.tab,
    required this.tokens,
    required this.l10n,
    required this.nodes,
    required this.onSwitch,
  });

  final PlayerDrawerTab tab;
  final RedfruitTokens tokens;
  final AppLocalizations l10n;
  final Map<PlayerDrawerTab, FocusNode> nodes;
  final ValueChanged<PlayerDrawerTab> onSwitch;

  @override
  Widget build(BuildContext context) {
    Widget pill(PlayerDrawerTab value, String label, String keySuffix) {
      return _TabPill(
        key: ValueKey<String>('player-drawer-tab-$keySuffix'),
        focusNode: nodes[value]!,
        label: label,
        selected: tab == value,
        autofocus: tab == value,
        tokens: tokens,
        onSelect: () => onSwitch(value),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        pill(PlayerDrawerTab.settings, l10n.playerMoreSettings, 'settings'),
        pill(PlayerDrawerTab.danmaku, l10n.settingsDanmaku, 'danmaku'),
        pill(PlayerDrawerTab.comments, l10n.playerComments, 'comments'),
        pill(PlayerDrawerTab.related, l10n.actionRelatedSeasons, 'related'),
      ],
    );
  }
}

/// Tab pill with its own focus node so tab switches can re-focus it.
class _TabPill extends StatefulWidget {
  const _TabPill({
    super.key,
    required this.focusNode,
    required this.label,
    required this.selected,
    required this.autofocus,
    required this.tokens,
    required this.onSelect,
  });

  final FocusNode focusNode;
  final String label;
  final bool selected;
  final bool autofocus;
  final RedfruitTokens tokens;
  final VoidCallback onSelect;

  @override
  State<_TabPill> createState() => _TabPillState();
}

class _TabPillState extends State<_TabPill> {
  bool _focused = false;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final foreground = widget.selected
        ? widget.tokens.accentOnFill
        : widget.tokens.labelPrimary;
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context, alignment: 0.4);
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: widget.selected
                ? widget.tokens.accent
                : const Color(0x22FFFFFF),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _focused ? widget.tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: RedfruitTokens.tvLabelMedium,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ),
      ),
    );
  }
}

/// A focusable comment card so long comment lists scroll with the D-pad.
class _CommentCard extends StatefulWidget {
  const _CommentCard({
    super.key,
    required this.userName,
    required this.text,
    required this.likes,
    required this.tokens,
  });

  final String userName;
  final String text;
  final int likes;
  final RedfruitTokens tokens;

  @override
  State<_CommentCard> createState() => _CommentCardState();
}

class _CommentCardState extends State<_CommentCard> {
  final FocusNode _node = FocusNode(debugLabel: 'player-comment-card');
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _node,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context, alignment: 0.4);
      },
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: _focused ? const Color(0x22FFFFFF) : const Color(0x11FFFFFF),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _focused ? widget.tokens.focusRim : Colors.transparent,
            width: 2,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    widget.userName,
                    style: TextStyle(
                      fontSize: RedfruitTokens.tvBodyMedium,
                      fontWeight: FontWeight.w600,
                      color: widget.tokens.labelPrimary,
                    ),
                  ),
                ),
                Text(
                  '♥ ${widget.likes}',
                  style: TextStyle(
                    fontSize: 13,
                    color: widget.tokens.labelSecondary,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              widget.text,
              style: TextStyle(
                fontSize: RedfruitTokens.tvBodyMedium,
                color: widget.tokens.labelSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PillGroup<T> extends StatelessWidget {
  const _PillGroup({
    required this.keyPrefix,
    required this.label,
    required this.tokens,
    required this.value,
    required this.options,
    required this.labelBuilder,
    required this.onSelected,
    this.keyBuilder,
  });

  final String keyPrefix;
  final String label;
  final RedfruitTokens tokens;
  final T value;
  final List<T> options;
  final String Function(T) labelBuilder;
  final ValueChanged<T> onSelected;
  final String Function(T)? keyBuilder;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: tokens.labelSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final T option in options)
              _Pill(
                key: ValueKey<String>(
                  '$keyPrefix-${keyBuilder?.call(option) ?? option.toString()}',
                ),
                label: labelBuilder(option),
                selected: option == value,
                tokens: tokens,
                onSelect: () => onSelected(option),
              ),
          ],
        ),
      ],
    );
  }
}

class _Pill extends StatefulWidget {
  const _Pill({
    super.key,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onSelect,
  });

  final String label;
  final bool selected;
  final RedfruitTokens tokens;
  final VoidCallback onSelect;

  @override
  State<_Pill> createState() => _PillState();
}

class _PillState extends State<_Pill> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final foreground = widget.selected
        ? widget.tokens.accentOnFill
        : widget.tokens.labelPrimary;
    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context, alignment: 0.4);
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: widget.selected
                ? widget.tokens.accent
                : const Color(0x22FFFFFF),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: _focused ? widget.tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: RedfruitTokens.tvLabelMedium,
              fontWeight: FontWeight.w500,
              color: foreground,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    super.key,
    required this.label,
    required this.value,
    required this.tokens,
    required this.l10n,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final RedfruitTokens tokens;
  final AppLocalizations l10n;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: RedfruitTokens.tvBodyMedium,
              fontWeight: FontWeight.w500,
              color: tokens.labelPrimary,
            ),
          ),
        ),
        _Pill(
          label: value ? l10n.commonOn : l10n.commonOff,
          selected: value,
          tokens: tokens,
          onSelect: () => onChanged(!value),
        ),
      ],
    );
  }
}

/// One focusable franchise sibling inside the Related pane.
class _RelatedCard extends StatefulWidget {
  const _RelatedCard({super.key, required this.work, required this.onSelect});

  final RelatedWorkDto work;
  final VoidCallback onSelect;

  @override
  State<_RelatedCard> createState() => _RelatedCardState();
}

class _RelatedCardState extends State<_RelatedCard> {
  final FocusNode _node = FocusNode(debugLabel: 'player-related-card');
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final RelatedWorkDto work = widget.work;
    final int? season = work.seasonNumber;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Focus(
        focusNode: _node,
        onKeyEvent: _onKey,
        onFocusChange: (bool focused) {
          setState(() => _focused = focused);
          if (focused) ensureFocusVisible(context, alignment: 0.4);
        },
        child: GestureDetector(
          onTap: widget.onSelect,
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 150),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _focused ? tokens.bgGrouped : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: _focused ? tokens.focusRim : Colors.transparent,
                width: 2,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _RelatedThumb(coverUrl: work.series.coverUrl),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        work.series.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: RedfruitTokens.tvBodyMedium,
                          fontWeight: FontWeight.w500,
                          color: tokens.labelPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: <Widget>[
                          if (season != null)
                            _RelatedMetaPill(label: '$_seasonLabel $season'),
                          if (work.series.episodeCount > 0)
                            _RelatedMetaPill(
                              label: l10n.detailTotalEpisodes(
                                work.series.episodeCount,
                              ),
                            ),
                          if (work.upcoming || work.series.upcoming)
                            _RelatedMetaPill(label: l10n.detailUpcoming),
                        ],
                      ),
                    ],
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

/// Small non-focusable status pill inside a related card.
class _RelatedMetaPill extends StatelessWidget {
  const _RelatedMetaPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0x22FFFFFF),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: RedfruitTokens.tvCaption,
          color: tokens.labelSecondary,
        ),
      ),
    );
  }
}

/// Cover thumbnail of a franchise sibling, resolved through the image proxy.
class _RelatedThumb extends ConsumerWidget {
  const _RelatedThumb({required this.coverUrl});

  final String coverUrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = RedfruitTokens.of(context);
    return SizedBox(
      width: 56,
      height: 84,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ProxyImage(
          rawUrl: coverUrl,
          cacheWidth: 168,
          placeholder: (_) => ColoredBox(color: tokens.bgGrouped),
        ),
      ),
    );
  }
}

/// No localized "Season" key exists yet; kept here so the UI stays translatable.
const String _seasonLabel = 'Season';

class _SmallButton extends StatefulWidget {
  const _SmallButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onSelect,
    this.focusNode,
  });

  final IconData icon;
  final String label;
  final VoidCallback onSelect;

  /// Injected so a caller can move focus here (e.g. the related retry pill).
  final FocusNode? focusNode;

  @override
  State<_SmallButton> createState() => _SmallButtonState();
}

class _SmallButtonState extends State<_SmallButton> {
  FocusNode? _owned;
  bool _focused = false;

  FocusNode get _node => widget.focusNode ?? (_owned ??= FocusNode());

  @override
  void dispose() {
    _owned?.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context, alignment: 0.4);
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: const Color(0x22FFFFFF),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _focused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(widget.icon, size: 18, color: tokens.labelPrimary),
              const SizedBox(width: 6),
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: RedfruitTokens.tvLabelMedium,
                  fontWeight: FontWeight.w500,
                  color: tokens.labelPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
