// SPDX-License-Identifier: GPL-3.0-only
// Right-edge glass drawer: comments, danmaku settings and playback settings.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/player/player_controller.dart';
import '../../data/settings_store.dart' as store;
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import 'player_viewmodel.dart';

/// Drawer pane titles that have no catalog entry yet.
const String _minutesSuffix = 'min';

/// The drawer that hosts comments, danmaku tuning and every playback setting.
class PlayerDrawer extends ConsumerStatefulWidget {
  const PlayerDrawer({
    super.key,
    required this.viewModel,
    required this.tab,
  });

  final PlayerViewModel viewModel;
  final PlayerDrawerTab tab;

  @override
  ConsumerState<PlayerDrawer> createState() => _PlayerDrawerState();
}

class _PlayerDrawerState extends ConsumerState<PlayerDrawer> {
  List<CommentDto> _comments = const <CommentDto>[];
  String? _cursor;
  bool _atEnd = false;
  bool _loading = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    if (widget.tab == PlayerDrawerTab.comments) _loadComments();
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
      final CommentPageDto page = await ref.read(bridgeProvider).comments(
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

  Future<void> _update(
    store.AppSettings Function(store.AppSettings) change,
  ) => ref.read(store.settingsProvider.notifier).update(change);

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
                        PlayerDrawerTab.danmaku => l10n.playerDanmakuSettings,
                        PlayerDrawerTab.settings => l10n.playerMoreSettings,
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
              const SizedBox(height: 16),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      ...switch (widget.tab) {
                        PlayerDrawerTab.comments => _commentsSection(l10n, tokens),
                        PlayerDrawerTab.danmaku => _danmakuSection(
                            l10n,
                            tokens,
                            settings,
                          ),
                        PlayerDrawerTab.settings =>
                          _settingsSection(l10n, tokens, settings, state),
                      },
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Comments
  // -------------------------------------------------------------------------

  List<Widget> _commentsSection(
    AppLocalizations l10n,
    RedfruitTokens tokens,
  ) {
    final children = <Widget>[];
    if (_comments.isEmpty && !_loading) {
      children.add(
        Text(
          _error == null ? l10n.commonEmpty : '${_error!}',
          style: TextStyle(fontSize: 15, color: tokens.labelSecondary),
        ),
      );
    }
    for (final comment in _comments) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      comment.userName,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
                      ),
                    ),
                  ),
                  Text(
                    '♥ ${comment.likes}',
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.labelSecondary,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                comment.text,
                style: TextStyle(fontSize: 15, color: tokens.labelSecondary),
              ),
            ],
          ),
        ),
      );
    }
    if (_loading) {
      children.add(
        Text(
          l10n.commonLoading,
          style: TextStyle(fontSize: 14, color: tokens.labelTertiary),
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
        onSelected: (int value) =>
            _update((store.AppSettings s) => s.copyWith(danmakuMaxLanes: value)),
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
}

/// Sleep-timer choice with no catalog entry.
const String _episodeEndLabel = 'End of episode';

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
    final foreground =
        widget.selected ? widget.tokens.accentOnFill : widget.tokens.labelPrimary;
    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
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
              fontSize: 14,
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
              fontSize: 15,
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

class _SmallButton extends StatefulWidget {
  const _SmallButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onSelect,
  });

  final IconData icon;
  final String label;
  final VoidCallback onSelect;

  @override
  State<_SmallButton> createState() => _SmallButtonState();
}

class _SmallButtonState extends State<_SmallButton> {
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
    final tokens = RedfruitTokens.of(context);
    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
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
                  fontSize: 14,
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
