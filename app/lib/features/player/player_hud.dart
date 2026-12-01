// SPDX-License-Identifier: GPL-3.0-only
// Single-row frosted-glass player HUD with the inline episode tray.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../core/player/player_controller.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../l10n/app_localizations.dart';

/// `Ep <n> / <total>` — no localized key exists for this compact label yet.
const String _episodeLabel = 'Ep';

/// The HUD that floats over the picture.
///
/// It is purely presentational: every action is a callback, so the screen keeps
/// owning playback state and the tests can drive either path.
class PlayerHud extends StatefulWidget {
  const PlayerHud({
    super.key,
    required this.title,
    required this.episodeNumber,
    required this.totalEpisodes,
    required this.qualityLabel,
    required this.snapshot,
    required this.speed,
    required this.playing,
    required this.danmakuEnabled,
    required this.trayOpen,
    required this.episodes,
    required this.episodeIndex,
    required this.playFocusNode,
    required this.onPlayPause,
    required this.onEpisodes,
    required this.onSpeed,
    required this.onQuality,
    required this.onDanmaku,
    required this.onComments,
    required this.onSettings,
    required this.onScrub,
    required this.onSelectEpisode,
  });

  final String title;
  final int episodeNumber;
  final int totalEpisodes;
  final String qualityLabel;
  final PlayerSnapshot snapshot;
  final double speed;
  final bool playing;
  final bool danmakuEnabled;
  final bool trayOpen;
  final List<EpisodeRefDto> episodes;
  final int episodeIndex;
  final FocusNode playFocusNode;
  final VoidCallback onPlayPause;
  final VoidCallback onEpisodes;
  final VoidCallback onSpeed;
  final VoidCallback onQuality;
  final VoidCallback onDanmaku;
  final VoidCallback onComments;
  final VoidCallback onSettings;
  final ValueChanged<Duration> onScrub;
  final ValueChanged<int> onSelectEpisode;

  /// Episodes per inline tray group.
  static const int groupSize = 20;

  /// Cells per tray row.
  static const int columns = 10;

  @override
  State<PlayerHud> createState() => _PlayerHudState();
}

class _PlayerHudState extends State<PlayerHud> {
  final FocusNode _scrubFocus = FocusNode(debugLabel: 'player-hud-scrubber');

  @override
  void dispose() {
    _scrubFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);

    return Stack(
      key: const ValueKey<String>('player-hud'),
      children: <Widget>[
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: _TopBar(
            title: widget.title,
            episodeLabel:
                '$_episodeLabel ${widget.episodeNumber} / ${widget.totalEpisodes}',
            qualityLabel: widget.qualityLabel,
            tokens: tokens,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (widget.trayOpen)
                Padding(
                  padding: const EdgeInsets.fromLTRB(32, 0, 32, 12),
                  child: _EpisodeTray(
                    episodes: widget.episodes,
                    episodeIndex: widget.episodeIndex,
                    onSelect: widget.onSelectEpisode,
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 0, 32, 28),
                child: LiquidGlassSurface(
                  variant: GlassVariant.clear,
                  borderRadius: const BorderRadius.all(Radius.circular(26)),
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _Scrubber(
                        focusNode: _scrubFocus,
                        position: widget.snapshot.position,
                        duration: widget.snapshot.duration,
                        buffered: widget.snapshot.buffered,
                        onScrub: widget.onScrub,
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: <Widget>[
                          Text(
                            _clock(widget.snapshot.position),
                            style: _timestampStyle(tokens),
                          ),
                          Text(
                            ' / ${_clock(widget.snapshot.duration)}',
                            style: _timestampStyle(
                              tokens,
                            ).copyWith(color: tokens.labelSecondary),
                          ),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: _ButtonRow(
                                  l10n: l10n,
                                  tokens: tokens,
                                  playing: widget.playing,
                                  speed: widget.speed,
                                  danmakuEnabled: widget.danmakuEnabled,
                                  trayOpen: widget.trayOpen,
                                  playFocusNode: widget.playFocusNode,
                                  onPlayPause: widget.onPlayPause,
                                  onEpisodes: widget.onEpisodes,
                                  onSpeed: widget.onSpeed,
                                  onQuality: widget.onQuality,
                                  onDanmaku: widget.onDanmaku,
                                  onComments: widget.onComments,
                                  onSettings: widget.onSettings,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

TextStyle _timestampStyle(RedfruitTokens tokens) => TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w500,
      color: tokens.labelPrimary,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );

/// `MM:SS`, or `H:MM:SS` past the hour.
String _clock(Duration value) {
  final total = value.inSeconds < 0 ? 0 : value.inSeconds;
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  String two(int number) => number.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:${two(minutes)}:${two(seconds)}';
  return '${two(minutes)}:${two(seconds)}';
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.episodeLabel,
    required this.qualityLabel,
    required this.tokens,
  });

  final String title;
  final String episodeLabel;
  final String qualityLabel;
  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xB3000000), Color(0x00000000)],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 24, 32, 40),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w600,
                  color: RedfruitTokens.mediaHudLabel,
                  shadows: <Shadow>[
                    Shadow(color: Color(0xCC000000), blurRadius: 8),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 20),
            Text(
              episodeLabel,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: RedfruitTokens.mediaHudLabel,
                fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 16),
            DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0x66101216),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.glassBorder, width: 1),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                child: Text(
                  qualityLabel,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: RedfruitTokens.mediaHudLabel,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Focusable timeline: LEFT/RIGHT nudge by ten seconds, OK resumes.
class _Scrubber extends StatefulWidget {
  const _Scrubber({
    required this.focusNode,
    required this.position,
    required this.duration,
    required this.buffered,
    required this.onScrub,
  });

  final FocusNode focusNode;
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final ValueChanged<Duration> onScrub;

  @override
  State<_Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends State<_Scrubber> {
  bool _focused = false;

  void _nudge(int seconds) {
    final target = widget.position + Duration(seconds: seconds);
    widget.onScrub(target);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    switch (remoteActionFor(event.logicalKey)) {
      case RemoteAction.left:
        _nudge(-10);
        return KeyEventResult.handled;
      case RemoteAction.right:
        _nudge(10);
        return KeyEventResult.handled;
      case _:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final durationMs = widget.duration.inMilliseconds;
    final progress = durationMs <= 0
        ? 0.0
        : (widget.position.inMilliseconds / durationMs).clamp(0.0, 1.0);
    final buffered = durationMs <= 0
        ? 0.0
        : (widget.buffered.inMilliseconds / durationMs).clamp(0.0, 1.0);

    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: () => _nudge(10),
        child: Semantics(
          slider: true,
          value: _clock(widget.position),
          child: Container(
            key: const ValueKey<String>('player-hud-scrubber'),
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _focused ? tokens.focusRim : Colors.transparent,
                width: 2,
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: SizedBox(
              height: 12,
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  final width = constraints.maxWidth;
                  return Stack(
                    children: <Widget>[
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 4,
                        child: Container(
                          height: 4,
                          decoration: BoxDecoration(
                            color: const Color(0x4DFFFFFF),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 0,
                        top: 4,
                        width: width * buffered,
                        child: Container(
                          height: 4,
                          decoration: BoxDecoration(
                            color: const Color(0x80FFFFFF),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 0,
                        top: 3,
                        width: width * progress,
                        child: Container(
                          height: 6,
                          decoration: BoxDecoration(
                            color: RedfruitTokens.mediaHudLabel,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ButtonRow extends StatelessWidget {
  const _ButtonRow({
    required this.l10n,
    required this.tokens,
    required this.playing,
    required this.speed,
    required this.danmakuEnabled,
    required this.trayOpen,
    required this.playFocusNode,
    required this.onPlayPause,
    required this.onEpisodes,
    required this.onSpeed,
    required this.onQuality,
    required this.onDanmaku,
    required this.onComments,
    required this.onSettings,
  });

  final AppLocalizations l10n;
  final RedfruitTokens tokens;
  final bool playing;
  final double speed;
  final bool danmakuEnabled;
  final bool trayOpen;
  final FocusNode playFocusNode;
  final VoidCallback onPlayPause;
  final VoidCallback onEpisodes;
  final VoidCallback onSpeed;
  final VoidCallback onQuality;
  final VoidCallback onDanmaku;
  final VoidCallback onComments;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: <Widget>[
        _HudButton(
          key: const ValueKey<String>('player-hud-play'),
          focusNode: playFocusNode,
          icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          label: playing ? l10n.playerPause : l10n.playerPlay,
          onSelect: onPlayPause,
        ),
        _HudButton(
          key: const ValueKey<String>('player-hud-episodes'),
          icon: Icons.grid_view_rounded,
          label: l10n.actionEpisodes,
          active: trayOpen,
          onSelect: onEpisodes,
        ),
        _HudButton(
          key: const ValueKey<String>('player-hud-speed'),
          icon: Icons.speed_rounded,
          label: '${l10n.playerSpeed} ${_speedLabel(speed)}',
          onSelect: onSpeed,
        ),
        _HudButton(
          key: const ValueKey<String>('player-hud-quality'),
          icon: Icons.high_quality_outlined,
          label: l10n.playerQuality,
          onSelect: onQuality,
        ),
        _HudButton(
          key: const ValueKey<String>('player-hud-danmaku'),
          icon: Icons.subtitles_outlined,
          label: l10n.settingsDanmaku,
          active: danmakuEnabled,
          onSelect: onDanmaku,
        ),
        _HudButton(
          key: const ValueKey<String>('player-hud-comments'),
          icon: Icons.forum_outlined,
          label: l10n.playerComments,
          onSelect: onComments,
        ),
        _HudButton(
          key: const ValueKey<String>('player-hud-settings'),
          icon: Icons.tune_rounded,
          label: l10n.playerMoreSettings,
          onSelect: onSettings,
        ),
      ],
    );
  }
}

String _speedLabel(double speed) {
  final text = speed.toStringAsFixed(speed == speed.roundToDouble() ? 1 : 2);
  return '${text}x';
}

/// One monochrome icon + label remote target with a visible focus rim.
class _HudButton extends StatefulWidget {
  const _HudButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onSelect,
    this.focusNode,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onSelect;
  final FocusNode? focusNode;
  final bool active;

  @override
  State<_HudButton> createState() => _HudButtonState();
}

class _HudButtonState extends State<_HudButton> {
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
    final foreground = widget.active
        ? tokens.labelPrimary
        : RedfruitTokens.mediaHudLabel;

    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context);
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 140),
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: widget.active ? const Color(0x33FFFFFF) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _focused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(widget.icon, size: 20, color: foreground),
              const SizedBox(width: 6),
              Text(
                widget.label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: foreground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The inline episode tray: 20 per group, ten per row, no jump-to pill.
class _EpisodeTray extends StatelessWidget {
  const _EpisodeTray({
    required this.episodes,
    required this.episodeIndex,
    required this.onSelect,
  });

  final List<EpisodeRefDto> episodes;
  final int episodeIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final groups = <List<int>>[];
    for (var start = 0; start < episodes.length; start += PlayerHud.groupSize) {
      final end = (start + PlayerHud.groupSize).clamp(0, episodes.length);
      groups.add(<int>[for (var i = start; i < end; i++) i]);
    }

    return LiquidGlassSurface(
      key: const ValueKey<String>('player-episode-tray'),
      variant: GlassVariant.clear,
      borderRadius: const BorderRadius.all(Radius.circular(22)),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 236),
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
            scrollbars: false,
          ),
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: groups.length,
            itemBuilder: (BuildContext context, int groupIndex) {
              final indices = groups[groupIndex];
              return Padding(
                padding: EdgeInsets.only(
                  bottom: groupIndex == groups.length - 1 ? 0 : 14,
                ),
                child: GridView.count(
                  crossAxisCount: PlayerHud.columns,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 52 / 42,
                  children: <Widget>[
                    for (final index in indices)
                      _EpisodeCell(
                        key: ValueKey<String>(
                          'player-episode-${episodes[index].id}',
                        ),
                        number: episodes[index].number,
                        current: index == episodeIndex,
                        onSelect: () => onSelect(index),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _EpisodeCell extends StatefulWidget {
  const _EpisodeCell({
    super.key,
    required this.number,
    required this.current,
    required this.onSelect,
  });

  final int number;
  final bool current;
  final VoidCallback onSelect;

  @override
  State<_EpisodeCell> createState() => _EpisodeCellState();
}

class _EpisodeCellState extends State<_EpisodeCell> {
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
    final background = widget.current
        ? tokens.accent
        : const Color(0x33FFFFFF);
    final foreground = widget.current
        ? tokens.accentOnFill
        : RedfruitTokens.mediaHudLabel;

    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: widget.onSelect,
        child: Container(
          width: 52,
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _focused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Text(
            '${widget.number}',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: foreground,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}
