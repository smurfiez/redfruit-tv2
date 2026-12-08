// SPDX-License-Identifier: GPL-3.0-only
// Frosted-glass player HUD: timestamp + hint, scrubber, button row and the
// inline episode tray.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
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
    required this.playback,
    required this.speed,
    required this.playing,
    required this.danmakuEnabled,
    required this.trayOpen,
    required this.favorite,
    required this.episodes,
    required this.episodeIndex,
    required this.playFocusNode,
    required this.episodesFocusNode,
    required this.favoriteFocusNode,
    required this.relatedFocusNode,
    required this.speedFocusNode,
    required this.qualityFocusNode,
    required this.danmakuFocusNode,
    required this.commentsFocusNode,
    required this.settingsFocusNode,
    required this.trayScopeNode,
    required this.onPlayPause,
    required this.onEpisodes,
    required this.onFavorite,
    required this.onRelated,
    required this.onSpeed,
    required this.onQuality,
    required this.onDanmaku,
    required this.onComments,
    required this.onSettings,
    required this.onScrub,
    required this.onSelectEpisode,
    this.onInteraction,
    this.topInset = 0,
  });

  final String title;
  final int episodeNumber;
  final int totalEpisodes;
  final String qualityLabel;

  /// 4 Hz playback channel; the timestamp and scrubber listen narrowly so the
  /// rest of the HUD does not rebuild on a position tick.
  final ValueListenable<PlayerSnapshot> playback;
  final double speed;
  final bool playing;
  final bool danmakuEnabled;
  final bool trayOpen;

  /// `true` when the current series is in the user's favourites.
  final bool favorite;
  final List<EpisodeRefDto> episodes;
  final int episodeIndex;
  final FocusNode playFocusNode;
  final FocusNode episodesFocusNode;
  final FocusNode favoriteFocusNode;
  final FocusNode relatedFocusNode;
  final FocusNode speedFocusNode;
  final FocusNode qualityFocusNode;
  final FocusNode danmakuFocusNode;
  final FocusNode commentsFocusNode;
  final FocusNode settingsFocusNode;
  final FocusScopeNode trayScopeNode;

  /// Called on HUD focus changes so the screen can reset the
  /// inactivity auto-hide timer.
  final VoidCallback? onInteraction;
  final VoidCallback onPlayPause;
  final VoidCallback onEpisodes;
  final VoidCallback onFavorite;
  final VoidCallback onRelated;
  final VoidCallback onSpeed;
  final VoidCallback onQuality;
  final VoidCallback onDanmaku;
  final VoidCallback onComments;
  final VoidCallback onSettings;
  final ValueChanged<Duration> onScrub;
  final ValueChanged<int> onSelectEpisode;

  /// Extra top padding for the title bar, so it never runs under the global
  /// frame-stats badge (top-left, ~26 dp tall) when that overlay is enabled.
  final double topInset;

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
            topInset: widget.topInset,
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
                    scopeNode: widget.trayScopeNode,
                    onSelect: widget.onSelectEpisode,
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 0, 32, 28),
                child: LiquidGlassSurface(
                  variant: GlassVariant.clear,
                  borderRadius: const BorderRadius.all(Radius.circular(26)),
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          ValueListenableBuilder<PlayerSnapshot>(
                            valueListenable: widget.playback,
                            builder:
                                (
                                  BuildContext context,
                                  PlayerSnapshot snapshot,
                                  Widget? child,
                                ) => Text(
                                  _clock(snapshot.position),
                                  style: _timestampStyle(tokens),
                                ),
                          ),
                          ValueListenableBuilder<PlayerSnapshot>(
                            valueListenable: widget.playback,
                            builder:
                                (
                                  BuildContext context,
                                  PlayerSnapshot snapshot,
                                  Widget? child,
                                ) => Text(
                                  ' / ${_clock(snapshot.duration)}',
                                  style: _timestampStyle(tokens)
                                      .copyWith(color: tokens.labelSecondary),
                                ),
                          ),
                          const Spacer(),
                          Flexible(
                            child: Text(
                              l10n.playerHudHint,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.labelTertiary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      _Scrubber(
                        focusNode: _scrubFocus,
                        playFocusNode: widget.playFocusNode,
                        playback: widget.playback,
                        onScrub: widget.onScrub,
                        onPlayPause: widget.onPlayPause,
                        onInteraction: widget.onInteraction,
                      ),
                      const SizedBox(height: 10),
                      // Full-width button row; FittedBox is only a safety net
                      // for narrow viewports.
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: _ButtonRow(
                          l10n: l10n,
                          tokens: tokens,
                          playing: widget.playing,
                          speed: widget.speed,
                          danmakuEnabled: widget.danmakuEnabled,
                          trayOpen: widget.trayOpen,
                          favorite: widget.favorite,
                          scrubFocusNode: _scrubFocus,
                          playFocusNode: widget.playFocusNode,
                          episodesFocusNode: widget.episodesFocusNode,
                          favoriteFocusNode: widget.favoriteFocusNode,
                          relatedFocusNode: widget.relatedFocusNode,
                          speedFocusNode: widget.speedFocusNode,
                          qualityFocusNode: widget.qualityFocusNode,
                          danmakuFocusNode: widget.danmakuFocusNode,
                          commentsFocusNode: widget.commentsFocusNode,
                          settingsFocusNode: widget.settingsFocusNode,
                          onInteraction: widget.onInteraction,
                          onPlayPause: widget.onPlayPause,
                          onEpisodes: widget.onEpisodes,
                          onFavorite: widget.onFavorite,
                          onRelated: widget.onRelated,
                          onSpeed: widget.onSpeed,
                          onQuality: widget.onQuality,
                          onDanmaku: widget.onDanmaku,
                          onComments: widget.onComments,
                          onSettings: widget.onSettings,
                        ),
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
    this.topInset = 0,
  });

  final String title;
  final String episodeLabel;
  final String qualityLabel;
  final RedfruitTokens tokens;
  final double topInset;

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
        padding: EdgeInsets.fromLTRB(32, 24 + topInset, 32, 40),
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
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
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

/// Focusable timeline: LEFT/RIGHT nudge by ten seconds, OK resumes,
/// DOWN drops to the play button.
class _Scrubber extends StatefulWidget {
  const _Scrubber({
    required this.focusNode,
    required this.playFocusNode,
    required this.playback,
    required this.onScrub,
    required this.onPlayPause,
    this.onInteraction,
  });

  final FocusNode focusNode;
  final FocusNode playFocusNode;
  final ValueListenable<PlayerSnapshot> playback;
  final ValueChanged<Duration> onScrub;
  final VoidCallback onPlayPause;
  final VoidCallback? onInteraction;

  @override
  State<_Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends State<_Scrubber> {
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    widget.playback.addListener(_onPlayback);
  }

  @override
  void didUpdateWidget(_Scrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playback != widget.playback) {
      oldWidget.playback.removeListener(_onPlayback);
      widget.playback.addListener(_onPlayback);
    }
  }

  @override
  void dispose() {
    widget.playback.removeListener(_onPlayback);
    super.dispose();
  }

  /// Repaints the timeline only; the HUD and the route stay untouched.
  void _onPlayback() {
    if (mounted) setState(() {});
  }

  void _nudge(int seconds) {
    final target = widget.playback.value.position + Duration(seconds: seconds);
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
      case RemoteAction.activate:
        widget.onPlayPause();
        return KeyEventResult.handled;
      case RemoteAction.down:
        widget.playFocusNode.requestFocus();
        return KeyEventResult.handled;
      case _:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final snapshot = widget.playback.value;
    final durationMs = snapshot.duration.inMilliseconds;
    final progress = durationMs <= 0
        ? 0.0
        : (snapshot.position.inMilliseconds / durationMs).clamp(0.0, 1.0);
    final buffered = durationMs <= 0
        ? 0.0
        : (snapshot.buffered.inMilliseconds / durationMs).clamp(0.0, 1.0);

    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) {
          ensureFocusVisible(context);
          widget.onInteraction?.call();
        }
      },
      child: GestureDetector(
        onTap: () => _nudge(10),
        child: Semantics(
          slider: true,
          value: _clock(snapshot.position),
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
                      if (_focused)
                        Positioned(
                          left: math
                              .max(0.0, width * progress - 6)
                              .clamp(0.0, math.max(0.0, width - 12))
                              .toDouble(),
                          top: 0,
                          child: Container(
                            width: 12,
                            height: 12,
                            decoration: const BoxDecoration(
                              color: RedfruitTokens.mediaHudLabel,
                              shape: BoxShape.circle,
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
    required this.favorite,
    required this.scrubFocusNode,
    required this.playFocusNode,
    required this.episodesFocusNode,
    required this.favoriteFocusNode,
    required this.relatedFocusNode,
    required this.speedFocusNode,
    required this.qualityFocusNode,
    required this.danmakuFocusNode,
    required this.commentsFocusNode,
    required this.settingsFocusNode,
    required this.onPlayPause,
    required this.onEpisodes,
    required this.onFavorite,
    required this.onRelated,
    required this.onSpeed,
    required this.onQuality,
    required this.onDanmaku,
    required this.onComments,
    required this.onSettings,
    this.onInteraction,
  });

  final AppLocalizations l10n;
  final RedfruitTokens tokens;
  final bool playing;
  final double speed;
  final bool danmakuEnabled;
  final bool trayOpen;
  final bool favorite;
  final FocusNode scrubFocusNode;
  final FocusNode playFocusNode;
  final FocusNode episodesFocusNode;
  final FocusNode favoriteFocusNode;
  final FocusNode relatedFocusNode;
  final FocusNode speedFocusNode;
  final FocusNode qualityFocusNode;
  final FocusNode danmakuFocusNode;
  final FocusNode commentsFocusNode;
  final FocusNode settingsFocusNode;
  final VoidCallback onPlayPause;
  final VoidCallback onEpisodes;
  final VoidCallback onFavorite;
  final VoidCallback onRelated;
  final VoidCallback onSpeed;
  final VoidCallback onQuality;
  final VoidCallback onDanmaku;
  final VoidCallback onComments;
  final VoidCallback onSettings;
  final VoidCallback? onInteraction;

  /// `UP` from any HUD button always lands on the scrubber, never drifts off
  /// the HUD.
  KeyEventResult _onRowKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.up) {
      scrubFocusNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      skipTraversal: true,
      canRequestFocus: false,
      onKeyEvent: _onRowKey,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.start,
        children: <Widget>[
          _HudButton(
            key: const ValueKey<String>('player-hud-play'),
            focusNode: playFocusNode,
            icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            label: playing ? l10n.playerPause : l10n.playerPlay,
            onSelect: onPlayPause,
            onInteraction: onInteraction,
          ),
          _HudButton(
            key: const ValueKey<String>('player-hud-episodes'),
            focusNode: episodesFocusNode,
            icon: Icons.grid_view_rounded,
            label: l10n.actionEpisodes,
            active: trayOpen,
            onSelect: onEpisodes,
            onInteraction: onInteraction,
          ),
          _HudButton(
            key: const ValueKey<String>('player-hud-speed'),
            focusNode: speedFocusNode,
            icon: Icons.speed_rounded,
            label: '${l10n.playerSpeed} ${_speedLabel(speed)}',
            onSelect: onSpeed,
            onInteraction: onInteraction,
          ),
          _HudButton(
            key: const ValueKey<String>('player-hud-quality'),
            focusNode: qualityFocusNode,
            icon: Icons.high_quality_outlined,
            label: l10n.playerQuality,
            onSelect: onQuality,
            onInteraction: onInteraction,
          ),
          _HudButton(
            key: const ValueKey<String>('player-hud-danmaku'),
            focusNode: danmakuFocusNode,
            icon: Icons.subtitles_outlined,
            label: l10n.settingsDanmaku,
            active: danmakuEnabled,
            onSelect: onDanmaku,
            onInteraction: onInteraction,
          ),
          _HudButton(
            key: const ValueKey<String>('player-hud-comments'),
            focusNode: commentsFocusNode,
            icon: Icons.forum_outlined,
            label: l10n.playerComments,
            onSelect: onComments,
            onInteraction: onInteraction,
          ),
          _HudButton(
            key: const ValueKey<String>('player-hud-settings'),
            focusNode: settingsFocusNode,
            icon: Icons.tune_rounded,
            label: l10n.playerMoreSettings,
            onSelect: onSettings,
            onInteraction: onInteraction,
          ),
          _HudButton(
            key: const ValueKey<String>('player-hud-favorite'),
            focusNode: favoriteFocusNode,
            icon: favorite
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            label: favorite ? l10n.homeUnfavorite : l10n.actionFavorite,
            active: favorite,
            onSelect: onFavorite,
            onInteraction: onInteraction,
          ),
          _HudButton(
            key: const ValueKey<String>('player-hud-related'),
            focusNode: relatedFocusNode,
            icon: Icons.layers_outlined,
            label: l10n.actionRelatedSeasons,
            onSelect: onRelated,
            onInteraction: onInteraction,
          ),
        ],
      ),
    );
  }
}

String _speedLabel(double speed) {
  final text = speed.toStringAsFixed(speed == speed.roundToDouble() ? 1 : 2);
  return '${text}x';
}

/// One monochrome icon + label remote target with a high-visibility TV focus
/// treatment: accent fill, focus rim and a slight scale-up.
class _HudButton extends StatefulWidget {
  const _HudButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onSelect,
    this.focusNode,
    this.active = false,
    this.onInteraction,
  });

  final IconData icon;
  final String label;
  final VoidCallback onSelect;
  final FocusNode? focusNode;
  final bool active;
  final VoidCallback? onInteraction;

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
    final focused = _focused;
    final Color background;
    final Color foreground;
    final Color borderColor;
    final double borderWidth;
    if (focused) {
      background = tokens.accent;
      foreground = tokens.accentOnFill;
      borderColor = tokens.focusRim;
      borderWidth = 2.5;
    } else if (widget.active) {
      background = const Color(0x33FFFFFF);
      foreground = tokens.accent;
      borderColor = Colors.transparent;
      borderWidth = 2;
    } else {
      background = Colors.transparent;
      foreground = RedfruitTokens.mediaHudLabel;
      borderColor = Colors.transparent;
      borderWidth = 2;
    }
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) {
          ensureFocusVisible(context);
          widget.onInteraction?.call();
        }
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedScale(
          scale: focused ? 1.06 : 1.0,
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 140),
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 140),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor, width: borderWidth),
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
                if (widget.active) ...<Widget>[
                  const SizedBox(width: 6),
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: focused ? tokens.accentOnFill : tokens.accent,
                      shape: BoxShape.circle,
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

/// The inline episode tray: 20 per group, ten per row, no jump-to pill.
/// Autofocuses the currently playing episode so `Episodes` lands there.
class _EpisodeTray extends StatefulWidget {
  const _EpisodeTray({
    required this.episodes,
    required this.episodeIndex,
    required this.scopeNode,
    required this.onSelect,
  });

  final List<EpisodeRefDto> episodes;
  final int episodeIndex;
  final FocusScopeNode scopeNode;
  final ValueChanged<int> onSelect;

  @override
  State<_EpisodeTray> createState() => _EpisodeTrayState();
}

class _EpisodeTrayState extends State<_EpisodeTray> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // The current episode cell autofocuses on mount; only pull focus to the
      // scope itself when nothing inside claimed it.
      if (!widget.scopeNode.hasFocus) widget.scopeNode.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final episodes = widget.episodes;
    final episodeIndex = widget.episodeIndex;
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
      child: FocusScope(
        node: widget.scopeNode,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 236),
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context)
                .copyWith(scrollbars: false),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: groups.length,
              itemBuilder: (BuildContext context, int groupIndex) {
                final indices = groups[groupIndex];
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    4,
                    4,
                    4,
                    groupIndex == groups.length - 1 ? 4 : 14,
                  ),
                  child: GridView.count(
                    crossAxisCount: PlayerHud.columns,
                    shrinkWrap: true,
                    clipBehavior: Clip.none,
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
                          autofocus: index == episodeIndex,
                          debugLabel:
                              'player-episode-cell-'
                              '${episodes[index].number}',
                          onSelect: () => widget.onSelect(index),
                        ),
                    ],
                  ),
                );
              },
            ),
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
    this.autofocus = false,
    this.debugLabel,
  });

  final int number;
  final bool current;
  final VoidCallback onSelect;
  final bool autofocus;
  final String? debugLabel;

  @override
  State<_EpisodeCell> createState() => _EpisodeCellState();
}

class _EpisodeCellState extends State<_EpisodeCell> {
  late final FocusNode _node = FocusNode(debugLabel: widget.debugLabel);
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
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final duration = disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 140);
    final focused = _focused;
    final current = widget.current;

    final Color background;
    final Color foreground;
    final Color borderColor;
    final double borderWidth;
    final FontWeight fontWeight;
    final List<BoxShadow>? shadows;

    if (focused) {
      background = tokens.accent;
      foreground = tokens.accentOnFill;
      borderColor = RedfruitTokens.mediaHudLabel;
      borderWidth = 2.5;
      fontWeight = FontWeight.w700;
      shadows = <BoxShadow>[
        BoxShadow(
          color: tokens.accent.withValues(alpha: 0.55),
          blurRadius: 12,
          spreadRadius: 1,
        ),
      ];
    } else if (current) {
      background = tokens.accent.withValues(alpha: 0.28);
      foreground = RedfruitTokens.mediaHudLabel;
      borderColor = tokens.accent;
      borderWidth = 1.5;
      fontWeight = FontWeight.w600;
      shadows = null;
    } else {
      background = const Color(0x26FFFFFF);
      foreground = RedfruitTokens.mediaHudLabel;
      borderColor = const Color(0x22FFFFFF);
      borderWidth = 1;
      fontWeight = FontWeight.w500;
      shadows = null;
    }

    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context, alignment: 0.5);
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedScale(
          scale: focused ? 1.08 : 1.0,
          duration: duration,
          child: AnimatedContainer(
            duration: duration,
            width: 52,
            height: 42,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor, width: borderWidth),
              boxShadow: shadows,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                Center(
                  child: Text(
                    '${widget.number}',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: fontWeight,
                      color: foreground,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
                if (current)
                  Positioned(
                    bottom: 4,
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: focused ? tokens.accentOnFill : tokens.accent,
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
