// SPDX-License-Identifier: GPL-3.0-only
// Opaque 2:3 poster tile for phone grids. Deliberately glass-free.

import 'package:flutter/material.dart';

import '../../bridge/dto.dart';
import '../../l10n/app_localizations.dart';
import '../../features/home/home_hero_card.dart';
import '../theme_tokens.dart';

/// Content-layer poster card: cover, scrim badges and a two-line title.
class MobilePosterCard extends StatefulWidget {
  const MobilePosterCard({
    super.key,
    required this.card,
    this.onTap,
    this.rank,
  });

  final SeriesCardDto card;
  final VoidCallback? onTap;

  /// Optional 1-based rank; renders a `#N` pill that wins over [SeriesCardDto.badge].
  final int? rank;

  @override
  State<MobilePosterCard> createState() => _MobilePosterCardState();
}

class _MobilePosterCardState extends State<MobilePosterCard> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (!mounted || _pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final card = widget.card;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final rank = widget.rank;
    final badge = rank != null
        ? '#$rank'
        : (card.badge.trim().isEmpty ? null : card.badge.trim());

    return Semantics(
      container: true,
      button: widget.onTap != null,
      label: card.title,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.onTap == null ? null : (_) => _setPressed(true),
        onTapUp: widget.onTap == null ? null : (_) => _setPressed(false),
        onTapCancel: widget.onTap == null ? null : () => _setPressed(false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed && !reduceMotion ? 0.97 : 1.0,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Flexible(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: ColoredBox(
                    color: tokens.bgElevated,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        HomeProxyImage(
                          rawUrl: card.coverUrl,
                          fit: BoxFit.cover,
                          cacheWidth: 360,
                        ),
                        const Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 56,
                          child: _PosterScrim(),
                        ),
                        Positioned(
                          left: 8,
                          bottom: 6,
                          child: Text(
                            l10n.detailTotalEpisodes(card.episodeCount),
                            maxLines: 1,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        if (badge != null)
                          Positioned(
                            top: 8,
                            left: 8,
                            child: _PosterBadge(
                              label: badge,
                              ranked: rank != null,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                card.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  height: 1.25,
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

class _PosterScrim extends StatelessWidget {
  const _PosterScrim();

  @override
  Widget build(BuildContext context) {
    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0x00000000), Color(0xCC000000)],
        ),
      ),
    );
  }
}

class _PosterBadge extends StatelessWidget {
  const _PosterBadge({required this.label, required this.ranked});

  final String label;
  final bool ranked;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: ranked ? RedfruitTokens.mediaHudFill : const Color(0xB3000000),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
    );
  }
}
