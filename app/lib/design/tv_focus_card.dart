// SPDX-License-Identifier: GPL-3.0-only
// The 10-foot focusable card: focus lift, specular rim, remote menu key.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/bridge.dart';
import '../core/focus/remote_key_handler.dart';
import '../core/focus/tv_focus_scope.dart';
import '../di.dart';
import 'theme_tokens.dart';

/// A focusable poster / episode / ranking card.
///
/// The card reserves margin so the 1.06 scale never clips, and only the focused
/// card draws the 2 px rim and elevation.
class AppleTvFocusCard extends ConsumerStatefulWidget {
  const AppleTvFocusCard({
    super.key,
    required this.width,
    required this.height,
    this.imageUrl,
    this.title,
    this.subtitle,
    this.badge,
    this.rank,
    this.onSelect,
    this.onMenuOrLongPress,
    this.focusNode,
    this.autofocus = false,
    this.onFocused,
  });

  final double width;
  final double height;
  final String? imageUrl;
  final String? title;
  final String? subtitle;
  final String? badge;
  final int? rank;
  final VoidCallback? onSelect;
  final VoidCallback? onMenuOrLongPress;
  final FocusNode? focusNode;
  final bool autofocus;
  final VoidCallback? onFocused;

  @override
  ConsumerState<AppleTvFocusCard> createState() => _AppleTvFocusCardState();
}

class _AppleTvFocusCardState extends ConsumerState<AppleTvFocusCard> {
  late final FocusNode _node = widget.focusNode ?? FocusNode();
  late final bool _ownsNode = widget.focusNode == null;
  bool _focused = false;

  @override
  void dispose() {
    if (_ownsNode) _node.dispose();
    super.dispose();
  }

  void _activate() => widget.onSelect?.call();

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    switch (remoteActionFor(event.logicalKey)) {
      case RemoteAction.activate:
        _activate();
        return KeyEventResult.handled;
      case RemoteAction.menu:
        widget.onMenuOrLongPress?.call();
        return KeyEventResult.handled;
      case _:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    return Padding(
      // Reserved breathing room: scaling to 1.06 must never clip the rim.
      padding: const EdgeInsets.all(10),
      child: Focus(
        focusNode: _node,
        autofocus: widget.autofocus,
        onKeyEvent: _onKey,
        onFocusChange: (focused) {
          setState(() => _focused = focused);
          if (focused) {
            widget.onFocused?.call();
            ensureFocusVisible(context);
          }
        },
        child: GestureDetector(
          onTap: _activate,
          onLongPress: widget.onMenuOrLongPress,
          child: AnimatedScale(
            scale: _focused ? 1.06 : 1.0,
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              width: widget.width,
              height: widget.height,
              decoration: BoxDecoration(
                color: tokens.bgElevated,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: _focused ? tokens.focusRim : Colors.transparent,
                  width: 2,
                ),
                boxShadow: _focused
                    ? const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x66000000),
                          blurRadius: 20,
                          offset: Offset(0, 10),
                        ),
                      ]
                    : const <BoxShadow>[],
              ),
              clipBehavior: Clip.hardEdge,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  RepaintBoundary(child: _Poster(rawUrl: widget.imageUrl)),
                  if (widget.badge != null)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: _Chip(label: widget.badge!),
                    ),
                  if (widget.rank != null)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: _RankPill(rank: widget.rank!, tokens: tokens),
                    ),
                  if (widget.title != null || widget.subtitle != null)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 10,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (widget.title != null)
                            Text(
                              widget.title!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: RedfruitTokens.mediaHudLabel,
                                shadows: const <Shadow>[
                                  Shadow(color: Color(0xCC000000), blurRadius: 6),
                                ],
                              ),
                            ),
                          if (widget.subtitle != null)
                            Text(
                              widget.subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w400,
                                color: RedfruitTokens.mediaHudLabel,
                                fontFeatures: <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                        ],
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
}

/// Loads posters through the Rust image proxy — never a raw upstream host.
class _Poster extends ConsumerStatefulWidget {
  const _Poster({this.rawUrl});

  final String? rawUrl;

  @override
  ConsumerState<_Poster> createState() => _PosterState();
}

class _PosterState extends ConsumerState<_Poster> {
  static final Expando<Map<String, String>> _proxyCache =
      Expando<Map<String, String>>('poster-proxy-cache');
  static const int _maxCacheEntries = 500;

  String? _resolvedUrl;

  Map<String, String> _cacheFor(Bridge bridge) =>
      _proxyCache[bridge] ??= <String, String>{};

  @override
  void initState() {
    super.initState();
    _syncUrl();
  }

  @override
  void didUpdateWidget(covariant _Poster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rawUrl != widget.rawUrl) {
      _syncUrl();
    }
  }

  void _syncUrl() {
    final raw = widget.rawUrl;
    if (raw == null || raw.isEmpty) {
      _resolvedUrl = null;
      return;
    }
    final bridge = ref.read(bridgeProvider);
    final cache = _cacheFor(bridge);
    final cached = cache[raw];
    if (cached != null && cached.isNotEmpty) {
      _resolvedUrl = cached;
      return;
    }
    _resolvedUrl = null;
    unawaited(_resolve(bridge, cache, raw));
  }

  Future<void> _resolve(
    Bridge bridge,
    Map<String, String> cache,
    String raw,
  ) async {
    try {
      final url = await bridge.imageProxyUrl(rawHttpsUrl: raw);
      if (url.isEmpty) return;
      if (cache.length >= _maxCacheEntries) {
        cache.remove(cache.keys.first);
      }
      cache[raw] = url;
      if (!mounted || widget.rawUrl != raw) return;
      setState(() => _resolvedUrl = url);
    } catch (_) {
      // Leave skeleton visible when proxy resolution fails.
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = _resolvedUrl;
    if (url == null || url.isEmpty) return const _Skeleton();
    return Image.network(
      url,
      fit: BoxFit.cover,
      cacheWidth: 360,
      cacheHeight: 520,
      gaplessPlayback: true,
      filterQuality: FilterQuality.low,
      errorBuilder: (context, error, stack) => const _Skeleton(),
      loadingBuilder: (context, child, progress) =>
          progress == null ? child : const _Skeleton(),
    );
  }
}

class _Skeleton extends StatelessWidget {
  const _Skeleton();

  @override
  Widget build(BuildContext context) => const ColoredBox(
        color: Color(0xFF1E2028),
        child: SizedBox.expand(),
      );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xCC101216),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: RedfruitTokens.mediaHudLabel,
            ),
          ),
        ),
      );
}

class _RankPill extends StatelessWidget {
  const _RankPill({required this.rank, required this.tokens});

  final int rank;
  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    final Color background;
    final Color foreground;
    switch (rank) {
      case 1:
        background = const Color(0xFFFFC53D);
        foreground = const Color(0xFF1D1D1F);
      case 2:
        background = const Color(0xFFC7CBD1);
        foreground = const Color(0xFF1D1D1F);
      case 3:
        background = const Color(0xFFC08A5E);
        foreground = const Color(0xFF1D1D1F);
      default:
        background = const Color(0xCC101216);
        foreground = RedfruitTokens.mediaHudLabel;
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Text(
          '#$rank',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: foreground,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
