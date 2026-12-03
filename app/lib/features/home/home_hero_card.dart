// SPDX-License-Identifier: GPL-3.0-only
// Focusable 16:9 home hero stage plus its dimmed neighbour posters.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/cover_image_cache.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';

/// Poster loader that always goes through the Rust image proxy.
///
/// The raw upstream URL never reaches `Image.network`, so the TV only ever
/// talks to the loopback proxy.
class HomeProxyImage extends ConsumerStatefulWidget {
  const HomeProxyImage({
    super.key,
    required this.rawUrl,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.opacity = 1.0,
  });

  final String rawUrl;
  final BoxFit fit;
  final int? cacheWidth;
  final double opacity;

  @override
  ConsumerState<HomeProxyImage> createState() => _HomeProxyImageState();
}

class _HomeProxyImageState extends ConsumerState<HomeProxyImage> {
  String? _resolvedUrl;

  @override
  void initState() {
    super.initState();
    _syncUrl();
  }

  @override
  void didUpdateWidget(covariant HomeProxyImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rawUrl != widget.rawUrl) {
      _syncUrl();
    }
  }

  void _syncUrl() {
    final bridge = ref.read(bridgeProvider);
    final cached = CoverImageCache.peek(bridge, widget.rawUrl);
    if (cached != null && cached.isNotEmpty) {
      _resolvedUrl = cached;
      return;
    }
    _resolvedUrl = null;
    unawaited(_resolve(bridge, widget.rawUrl));
  }

  Future<void> _resolve(Bridge bridge, String raw) async {
    try {
      final url = await CoverImageCache.resolve(bridge, raw);
      if (url.isEmpty) return;
      if (!mounted || widget.rawUrl != raw) return;
      setState(() => _resolvedUrl = url);
    } catch (_) {
      // Leave the skeleton visible when proxy resolution fails.
    }
  }

  @override
  Widget build(BuildContext context) {
    final String? url = _resolvedUrl;
    if (url == null || url.isEmpty) return const _PosterFallback();
    return Image.network(
      url,
      fit: widget.fit,
      cacheWidth: widget.cacheWidth,
      opacity: widget.opacity < 1.0
          ? AlwaysStoppedAnimation<double>(widget.opacity)
          : null,
      errorBuilder: (context, error, stack) => const _PosterFallback(),
      loadingBuilder: (context, child, progress) =>
          progress == null ? child : const _PosterFallback(),
    );
  }
}

class _PosterFallback extends StatelessWidget {
  const _PosterFallback();

  @override
  Widget build(BuildContext context) =>
      const ColoredBox(color: Color(0xFF1E2028), child: SizedBox.expand());
}

/// The focused drama: poster (or live preview surface), scrim, title, remote keys.
class HomeHeroCard extends StatefulWidget {
  const HomeHeroCard({
    super.key,
    required this.card,
    required this.width,
    required this.height,
    this.video,
    this.hidePoster = false,
    this.showPlayHint = false,
    this.focusNode,
    this.autofocus = false,
    this.onLeft,
    this.onRight,
    this.onActivate,
    this.onUp,
    this.onDown,
    this.onFocusChange,
  });

  final SeriesCardDto card;
  final double width;
  final double height;

  /// Live preview surface, shown over the poster once the stream is open.
  final Widget? video;

  /// Skip painting the hidden poster behind an active video surface.
  final bool hidePoster;

  /// Poster + play icon while `homeAutoPlay` waits for an OK press.
  final bool showPlayHint;

  final FocusNode? focusNode;
  final bool autofocus;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback? onActivate;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final ValueChanged<bool>? onFocusChange;

  @override
  State<HomeHeroCard> createState() => _HomeHeroCardState();
}

class _HomeHeroCardState extends State<HomeHeroCard> {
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
        widget.onLeft?.call();
        return KeyEventResult.handled;
      case RemoteAction.right:
        widget.onRight?.call();
        return KeyEventResult.handled;
      case RemoteAction.activate:
        widget.onActivate?.call();
        return KeyEventResult.handled;
      case RemoteAction.down:
        widget.onDown?.call();
        return KeyEventResult.handled;
      case RemoteAction.up:
        if (widget.onUp != null) {
          widget.onUp!();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      case RemoteAction.back:
      case RemoteAction.menu:
      case RemoteAction.playPause:
      case RemoteAction.play:
      case RemoteAction.pause:
      case RemoteAction.fastForward:
      case RemoteAction.rewind:
      case RemoteAction.nextTrack:
      case RemoteAction.prevTrack:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final card = widget.card;

    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (focused) {
        setState(() => _focused = focused);
        widget.onFocusChange?.call(focused);
      },
      child: GestureDetector(
        onTap: widget.onActivate,
        child: AnimatedScale(
          scale: _focused ? 1.02 : 1.0,
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: SizedBox(
            width: widget.width,
            height: widget.height,
            child: Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: <Widget>[
                if (!widget.hidePoster)
                  RepaintBoundary(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: tokens.bgElevated,
                        borderRadius: BorderRadius.circular(26),
                        boxShadow: const <BoxShadow>[
                          BoxShadow(
                            color: Color(0x66000000),
                            blurRadius: 28,
                            offset: Offset(0, 14),
                          ),
                        ],
                      ),
                    ),
                  ),
                ClipRRect(
                  clipBehavior: Clip.hardEdge,
                  borderRadius: BorderRadius.circular(26),
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      if (!widget.hidePoster)
                        RepaintBoundary(
                          child: HomeProxyImage(
                            rawUrl: card.coverUrl,
                            cacheWidth: 1024,
                          ),
                        ),
                      if (widget.video != null)
                        Positioned.fill(
                          child: RepaintBoundary(child: widget.video!),
                        ),
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: Stack(
                            fit: StackFit.expand,
                            children: <Widget>[
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: <Color>[
                                      Colors.transparent,
                                      tokens.bgBase.withValues(alpha: 0.86),
                                    ],
                                    stops: const <double>[0.45, 1.0],
                                  ),
                                ),
                              ),
                              if (widget.showPlayHint)
                                const Center(child: _PlayHint()),
                              Positioned(
                                left: 30,
                                right: 30,
                                bottom: 24,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      card.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 34,
                                        fontWeight: FontWeight.w700,
                                        color: RedfruitTokens.mediaHudLabel,
                                        height: 1.15,
                                        shadows: <Shadow>[
                                          Shadow(
                                            color: Color(0xCC000000),
                                            blurRadius: 10,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    _HeroMeta(card: card),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                IgnorePointer(
                  child: AnimatedContainer(
                    duration: disableAnimations
                        ? Duration.zero
                        : const Duration(milliseconds: 180),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(26),
                      border: Border.all(
                        color: _focused ? tokens.focusRim : tokens.glassBorder,
                        width: _focused ? 3 : 1,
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

class _HeroMeta extends StatelessWidget {
  const _HeroMeta({required this.card});

  final SeriesCardDto card;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final score = card.score;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (card.badge.isNotEmpty) ...<Widget>[
          _MetaPill(label: card.badge, highlighted: true),
          const SizedBox(width: 10),
        ],
        if (score != null && score.isNotEmpty) ...<Widget>[
          _MetaPill(label: score, accent: tokens.accent),
          const SizedBox(width: 10),
        ],
        // The upstream badge already reads "共 N 集"; only derive the label when
        // it is absent, otherwise the same text renders twice.
        if (card.badge.isEmpty && card.episodeCount > 0)
          Text(
            AppLocalizations.of(context).detailTotalEpisodes(card.episodeCount),
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: RedfruitTokens.mediaHudLabel,
              fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              shadows: <Shadow>[
                Shadow(color: Color(0xCC000000), blurRadius: 8),
              ],
            ),
          ),
      ],
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({required this.label, this.accent, this.highlighted = false});

  final String label;
  final Color? accent;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final color =
        accent ?? (highlighted ? tokens.focusRim : tokens.labelSecondary);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0x66101216),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ),
    );
  }
}

class _PlayHint extends StatelessWidget {
  const _PlayHint();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 84,
      height: 84,
      decoration: const BoxDecoration(
        color: Color(0x99101216),
        shape: BoxShape.circle,
        border: Border.fromBorderSide(BorderSide(color: Color(0x66FFFFFF))),
      ),
      child: const Icon(
        Icons.play_arrow_rounded,
        size: 48,
        color: RedfruitTokens.mediaHudLabel,
      ),
    );
  }
}

/// A dimmed, slightly scaled neighbour poster peeking beside the hero stage.
class HomeHeroNeighbour extends StatelessWidget {
  const HomeHeroNeighbour({
    super.key,
    required this.card,
    required this.width,
    required this.height,
  });

  final SeriesCardDto card;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Transform.scale(
        scale: 0.86,
        child: SizedBox(
          width: width,
          height: height,
          child: ClipRRect(
            clipBehavior: Clip.hardEdge,
            borderRadius: BorderRadius.circular(22),
            child: HomeProxyImage(
              rawUrl: card.coverUrl,
              cacheWidth: 640,
              opacity: 0.55,
            ),
          ),
        ),
      ),
    );
  }
}
