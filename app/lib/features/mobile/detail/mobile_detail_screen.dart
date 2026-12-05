// SPDX-License-Identifier: GPL-3.0-only
// Phone Detail: blurred hero, resume/play CTA, favourite, reserve, related and
// producer sheets, synopsis and the episode range grid.
//
// State comes from the shared `detailControllerProvider(seriesId)`, so the
// favourite flag, resume point and related works are the exact same ones the TV
// detail page and the player HUD use.

import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/bridge.dart';
import '../../../core/favorite_revision.dart';
import '../../../core/haptics.dart';
import '../../../core/session.dart';
import '../../../design/liquid_glass.dart';
import '../../../design/mobile/mobile_bottom_sheet.dart';
import '../../../design/theme_tokens.dart';
import '../../../di.dart';
import '../../../l10n/app_localizations.dart';
import '../../detail/detail_controller.dart';
import '../../home/home_hero_card.dart';

/// Episodes per range pill.
const int _rangeSize = 30;

/// The pushed detail page for one series.
class MobileDetailScreen extends ConsumerStatefulWidget {
  const MobileDetailScreen({super.key, required this.seriesId});

  final String seriesId;

  @override
  ConsumerState<MobileDetailScreen> createState() => _MobileDetailScreenState();
}

class _MobileDetailScreenState extends ConsumerState<MobileDetailScreen> {
  /// The range the user picked; `null` follows the resume point automatically.
  int? _pickedRange;

  @override
  void initState() {
    super.initState();
    // `load()` publishes its loading state immediately, so it cannot run inside
    // a widget life-cycle that is still building the tree.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(detailControllerProvider(widget.seriesId).notifier).load(),
      );
    });
  }

  // ---------------------------------------------------------------------------
  // Navigation
  // ---------------------------------------------------------------------------

  void _back() {
    if (context.canPop()) {
      context.pop();
      return;
    }
    context.go('/library');
  }

  void _play(String episodeId, {int? startMs}) {
    if (episodeId.isEmpty) return;
    final String query = startMs == null ? '' : '?startMs=$startMs';
    context.push('/player/${widget.seriesId}/$episodeId$query');
  }

  void _playPrimary(DetailSnapshot snapshot) {
    final detail = snapshot.detail;
    if (detail == null) return;
    final resume = snapshot.resume;
    if (resume != null) {
      _play(resume.episodeId, startMs: resume.positionMs);
      return;
    }
    _play(detail.episodes.isEmpty ? '' : detail.episodes.first.id);
  }

  Future<void> _toggleFavorite(DetailController controller) async {
    AppHaptics.light();
    await controller.toggleFavorite();
  }

  Future<void> _reserve(DetailSnapshot snapshot) async {
    final signedIn = ref.read(sessionProvider).signedIn;
    if (!signedIn) {
      AppHaptics.selection();
      context.push('/account');
      return;
    }
    AppHaptics.medium();
    await ref
        .read(detailControllerProvider(widget.seriesId).notifier)
        .reserve();
  }

  void _openProducer(ProducerInfoDto producer) {
    final l10n = AppLocalizations.of(context);
    unawaited(
      showMobileSheet<void>(
        context: context,
        title: l10n.actionProducerWorks,
        initialSize: 0.66,
        builder: (BuildContext sheetContext, ScrollController scroll) =>
            _ProducerSheetBody(
              producerId: producer.id,
              producerName: producer.name,
              controller: scroll,
              onOpen: (String seriesId) {
                Navigator.of(sheetContext).pop();
                context.push('/detail/$seriesId');
              },
            ),
      ),
    );
  }

  void _openRelated(DetailSnapshot snapshot) {
    final l10n = AppLocalizations.of(context);
    unawaited(
      showMobileSheet<void>(
        context: context,
        title: l10n.actionRelatedSeasons,
        initialSize: 0.58,
        builder: (BuildContext sheetContext, ScrollController scroll) =>
            _RelatedSheetBody(
              works: snapshot.relatedWorks,
              failed: snapshot.relatedFailed,
              emptyLabel: l10n.libraryEmpty,
              retryLabel: l10n.errorRetry,
              controller: scroll,
              onRetry: () => unawaited(
                ref
                    .read(detailControllerProvider(widget.seriesId).notifier)
                    .reload(),
              ),
              onOpen: (String seriesId) {
                Navigator.of(sheetContext).pop();
                context.push('/detail/$seriesId');
              },
            ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final snapshot = ref.watch(detailControllerProvider(widget.seriesId));
    final controller = ref.read(
      detailControllerProvider(widget.seriesId).notifier,
    );

    // A favourite toggled in the player HUD bumps the revision; re-read the
    // local row without re-fetching the detail.
    ref.listen<int>(favoriteRevisionProvider, (int? previous, int next) {
      unawaited(controller.refreshFavorite());
    });

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: Stack(
        children: <Widget>[
          _body(snapshot, controller, tokens, l10n),
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: _GlassCircleButton(
                buttonKey: const ValueKey<String>('mobile-detail-back'),
                icon: Icons.arrow_back_ios_new_rounded,
                label: l10n.commonClose,
                tokens: tokens,
                onTap: _back,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(
    DetailSnapshot snapshot,
    DetailController controller,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    final detail = snapshot.detail;
    if (detail == null) {
      if (snapshot.loading) {
        return Center(
          child: SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              valueColor: AlwaysStoppedAnimation<Color>(tokens.accent),
            ),
          ),
        );
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              l10n.errorTitle,
              style: TextStyle(fontSize: 15, color: tokens.labelSecondary),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 44,
              width: 128,
              child: Material(
                color: tokens.bgElevated,
                borderRadius: BorderRadius.circular(22),
                child: InkWell(
                  key: const ValueKey<String>('mobile-detail-retry'),
                  borderRadius: BorderRadius.circular(22),
                  onTap: () => unawaited(controller.reload()),
                  child: Center(
                    child: Text(
                      l10n.errorRetry,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final ranges = _ranges(detail.episodes.length);
    final int activeRange =
        _pickedRange != null && _pickedRange! < ranges.length
        ? _pickedRange!
        : _rangeForEpisode(detail, snapshot.resume?.episodeId, ranges.length);
    final List<EpisodeRefDto> visible = detail.episodes
        .skip(ranges[activeRange].start)
        .take(ranges[activeRange].end - ranges[activeRange].start)
        .toList(growable: false);

    return CustomScrollView(
      key: const ValueKey<String>('mobile-detail-scroll'),
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: _Hero(
            detail: detail,
            tokens: tokens,
            l10n: l10n,
            onProducer: _openProducer,
          ),
        ),
        SliverToBoxAdapter(
          child: _actions(snapshot, controller, detail, tokens, l10n),
        ),
        if (detail.description.isNotEmpty)
          SliverToBoxAdapter(
            child: _synopsis(detail, snapshot, controller, tokens, l10n),
          ),
        SliverToBoxAdapter(
          child: _episodesHeader(detail, ranges, activeRange, tokens, l10n),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 5,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 1.28,
            ),
            delegate: SliverChildBuilderDelegate((
              BuildContext context,
              int index,
            ) {
              final EpisodeRefDto episode = visible[index];
              final bool active = snapshot.resume?.episodeId == episode.id;
              return _EpisodeCell(
                cellKey: ValueKey<String>(
                  'mobile-detail-episode-${episode.id}',
                ),
                number: episode.number,
                active: active,
                tokens: tokens,
                onTap: () => _play(
                  episode.id,
                  startMs: active ? snapshot.resume?.positionMs : null,
                ),
              );
            }, childCount: visible.length),
          ),
        ),
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 28),
        ),
      ],
    );
  }

  Widget _actions(
    DetailSnapshot snapshot,
    DetailController controller,
    SeriesDetailDto detail,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    final resume = snapshot.resume;
    final primaryLabel = resume == null
        ? l10n.homePlayEp1
        : l10n.actionContinueEp(resume.episodeNumber);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 48,
            child: Material(
              color: tokens.accent,
              borderRadius: BorderRadius.circular(24),
              child: InkWell(
                key: const ValueKey<String>('mobile-detail-primary'),
                borderRadius: BorderRadius.circular(24),
                onTap: () {
                  AppHaptics.selection();
                  _playPrimary(snapshot);
                },
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(
                      Icons.play_arrow_rounded,
                      size: 22,
                      color: tokens.accentOnFill,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      primaryLabel,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: tokens.accentOnFill,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: _SecondaryButton(
                  buttonKey: const ValueKey<String>('mobile-detail-favorite'),
                  icon: snapshot.favorite
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  iconColor: snapshot.favorite
                      ? tokens.accent
                      : tokens.labelPrimary,
                  label: snapshot.favorite
                      ? l10n.homeUnfavorite
                      : l10n.actionFavorite,
                  tokens: tokens,
                  onTap: () => unawaited(_toggleFavorite(controller)),
                ),
              ),
              if (detail.upcoming) ...<Widget>[
                const SizedBox(width: 8),
                Expanded(
                  child: _SecondaryButton(
                    buttonKey: const ValueKey<String>('mobile-detail-reserve'),
                    icon: snapshot.reserved
                        ? Icons.check_rounded
                        : Icons.notifications_none_rounded,
                    label: snapshot.reserved
                        ? l10n.detailReserved
                        : (ref.read(sessionProvider).signedIn
                              ? l10n.detailReserve
                              : l10n.detailSignInToReserve),
                    tokens: tokens,
                    onTap: () => unawaited(_reserve(snapshot)),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Expanded(
                child: _SecondaryButton(
                  buttonKey: const ValueKey<String>('mobile-detail-related'),
                  icon: Icons.layers_outlined,
                  label: l10n.actionRelatedCount(snapshot.relatedCount),
                  tokens: tokens,
                  onTap: () => _openRelated(snapshot),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _synopsis(
    SeriesDetailDto detail,
    DetailSnapshot snapshot,
    DetailController controller,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Material(
        color: tokens.bgElevated,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: const ValueKey<String>('mobile-detail-synopsis'),
          borderRadius: BorderRadius.circular(14),
          onTap: controller.toggleSynopsis,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.detailSynopsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                    color: tokens.labelSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  detail.description,
                  maxLines: snapshot.synopsisExpanded ? 40 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.45,
                    color: tokens.labelPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _episodesHeader(
    SeriesDetailDto detail,
    List<_EpisodeRange> ranges,
    int activeRange,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.actionEpisodes,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: tokens.labelPrimary,
            ),
          ),
          if (ranges.length > 1) ...<Widget>[
            const SizedBox(height: 10),
            SingleChildScrollView(
              key: const ValueKey<String>('mobile-detail-ranges'),
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  for (int i = 0; i < ranges.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(width: 8),
                    _RangePill(
                      pillKey: ValueKey<String>('mobile-detail-range-$i'),
                      label: '${ranges[i].start + 1}–${ranges[i].end}',
                      selected: i == activeRange,
                      tokens: tokens,
                      onTap: () {
                        AppHaptics.selection();
                        setState(() => _pickedRange = i);
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Episode ranges
  // ---------------------------------------------------------------------------

  List<_EpisodeRange> _ranges(int total) {
    final ranges = <_EpisodeRange>[];
    for (int start = 0; start < total; start += _rangeSize) {
      final end = start + _rangeSize < total ? start + _rangeSize : total;
      ranges.add(_EpisodeRange(start, end));
    }
    if (ranges.isEmpty) ranges.add(const _EpisodeRange(0, 0));
    return ranges;
  }

  int _rangeForEpisode(
    SeriesDetailDto detail,
    String? episodeId,
    int rangeCount,
  ) {
    if (episodeId == null) return 0;
    final index = detail.episodes.indexWhere(
      (EpisodeRefDto episode) => episode.id == episodeId,
    );
    if (index < 0) return 0;
    final range = index ~/ _rangeSize;
    return range < rangeCount ? range : 0;
  }
}

// -----------------------------------------------------------------------------
// Hero
// -----------------------------------------------------------------------------

class _Hero extends StatelessWidget {
  const _Hero({
    required this.detail,
    required this.tokens,
    required this.l10n,
    required this.onProducer,
  });

  final SeriesDetailDto detail;
  final RedfruitTokens tokens;
  final AppLocalizations l10n;
  final ValueChanged<ProducerInfoDto> onProducer;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 312,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // Blur a 240px-wide decode and scale it up instead of filtering the
          // full-bleed image: a full-resolution blur stalls the raster thread
          // and makes the page feel frozen while the cover loads.
          Positioned.fill(
            child: RepaintBoundary(
              child: FittedBox(
                fit: BoxFit.cover,
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
                  child: SizedBox(
                    width: 240,
                    height: 360,
                    child: HomeProxyImage(
                      rawUrl: detail.coverUrl,
                      fit: BoxFit.cover,
                      cacheWidth: 240,
                    ),
                  ),
                ),
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  tokens.bgBase.withValues(alpha: 0.30),
                  tokens.bgBase.withValues(alpha: 0.82),
                  tokens.bgBase,
                ],
                stops: const <double>[0, 0.55, 1],
              ),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                _cover(),
                const SizedBox(width: 14),
                Expanded(child: _metadata()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _cover() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 116,
        height: 164,
        child: ColoredBox(
          color: tokens.bgElevated,
          child: HomeProxyImage(
            rawUrl: detail.coverUrl,
            fit: BoxFit.cover,
            cacheWidth: 348,
          ),
        ),
      ),
    );
  }

  Widget _metadata() {
    final producer = detail.producer;
    final pills = <Widget>[
      if (detail.upcoming)
        _MetaPill(text: l10n.detailUpcoming, highlighted: true, tokens: tokens),
      if (detail.statusLabel.trim().isNotEmpty)
        _MetaPill(text: detail.statusLabel, tokens: tokens),
      _MetaPill(
        text: l10n.detailTotalEpisodes(detail.totalEpisodes),
        tokens: tokens,
      ),
      for (final String tag in detail.tags.take(2))
        _MetaPill(text: tag, tokens: tokens),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          detail.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            height: 1.2,
            color: tokens.labelPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: pills),
        if (producer != null) ...<Widget>[
          const SizedBox(height: 10),
          _producerPill(producer),
        ],
      ],
    );
  }

  Widget _producerPill(ProducerInfoDto producer) {
    return Semantics(
      button: true,
      label: l10n.actionProducerWorks,
      child: GestureDetector(
        key: const ValueKey<String>('mobile-detail-producer'),
        behavior: HitTestBehavior.opaque,
        onTap: () => onProducer(producer),
        // The pill is 30 pt tall by design; the hit region is padded out to the
        // 44 pt HIG minimum without growing the visible capsule.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            widthFactor: 1,
            child: Container(
              constraints: const BoxConstraints(minHeight: 30),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: tokens.glassFillRegular,
                borderRadius: BorderRadius.circular(15),
                border: Border.all(color: tokens.glassBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.movie_filter_outlined,
                    size: 13,
                    color: tokens.labelSecondary,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      _detailProducerLabel(l10n, producer.name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: tokens.labelPrimary,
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
}

/// `Producer: {name}` — pulled out so the pill stays one line of logic.
String _detailProducerLabel(AppLocalizations l10n, String name) =>
    l10n.detailProducer(name);

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.text,
    required this.tokens,
    this.highlighted = false,
  });

  final String text;
  final RedfruitTokens tokens;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: highlighted
            ? tokens.accent.withValues(alpha: 0.18)
            : tokens.bgElevated.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: highlighted ? tokens.accent : tokens.labelSecondary,
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Action pieces
// -----------------------------------------------------------------------------

class _SecondaryButton extends StatelessWidget {
  const _SecondaryButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.tokens,
    required this.onTap,
    this.iconColor,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final RedfruitTokens tokens;
  final VoidCallback onTap;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: SizedBox(
        height: 44,
        child: Material(
          color: tokens.bgElevated,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            key: buttonKey,
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              AppHaptics.selection();
              onTap();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(icon, size: 17, color: iconColor ?? tokens.labelPrimary),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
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
}

class _RangePill extends StatelessWidget {
  const _RangePill({
    required this.pillKey,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final Key pillKey;
  final String label;
  final bool selected;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        key: pillKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 34, minWidth: 44),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: selected ? tokens.accent : tokens.bgElevated,
            borderRadius: BorderRadius.circular(17),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? tokens.accentOnFill : tokens.labelSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.cellKey,
    required this.number,
    required this.active,
    required this.tokens,
    required this.onTap,
  });

  final Key cellKey;
  final int number;
  final bool active;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: active,
      label: AppLocalizations.of(context).mobileEpisodeShort(number),
      child: Material(
        color: active ? tokens.accent : tokens.bgElevated,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: cellKey,
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Center(
            child: Text(
              '$number',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: active ? tokens.accentOnFill : tokens.labelPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.tokens,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: SizedBox(
        key: buttonKey,
        width: 44,
        height: 44,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: LiquidGlassSurface(
              variant: GlassVariant.clear,
              borderRadius: const BorderRadius.all(Radius.circular(22)),
              child: Icon(icon, size: 18, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Sheets
// -----------------------------------------------------------------------------

class _RelatedSheetBody extends StatelessWidget {
  const _RelatedSheetBody({
    required this.works,
    required this.failed,
    required this.emptyLabel,
    required this.retryLabel,
    required this.controller,
    required this.onRetry,
    required this.onOpen,
  });

  final List<RelatedWorkDto> works;
  final bool failed;
  final String emptyLabel;
  final String retryLabel;
  final ScrollController controller;
  final VoidCallback onRetry;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    if (failed && works.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              emptyLabel,
              style: TextStyle(fontSize: 14, color: tokens.labelTertiary),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 44,
              width: 120,
              child: Material(
                color: tokens.bgElevated,
                borderRadius: BorderRadius.circular(22),
                child: InkWell(
                  key: const ValueKey<String>('mobile-detail-related-retry'),
                  borderRadius: BorderRadius.circular(22),
                  onTap: onRetry,
                  child: Center(
                    child: Text(
                      retryLabel,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (works.isEmpty) {
      return Center(
        child: Text(
          emptyLabel,
          style: TextStyle(fontSize: 14, color: tokens.labelTertiary),
        ),
      );
    }
    return ListView.separated(
      key: const ValueKey<String>('mobile-detail-related-list'),
      controller: controller,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: works.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (BuildContext context, int index) {
        final work = works[index];
        return _SheetSeriesRow(
          rowKey: ValueKey<String>('mobile-detail-related-${work.series.id}'),
          card: work.series,
          badge: work.upcoming
              ? null
              : (work.seasonNumber == null
                    ? null
                    : '${AppLocalizations.of(context).mobileSeason} '
                          '${work.seasonNumber}'),
          tokens: tokens,
          onTap: () => onOpen(work.series.id),
        );
      },
    );
  }
}

class _ProducerSheetBody extends ConsumerStatefulWidget {
  const _ProducerSheetBody({
    required this.producerId,
    required this.producerName,
    required this.controller,
    required this.onOpen,
  });

  final String producerId;
  final String producerName;
  final ScrollController controller;
  final ValueChanged<String> onOpen;

  @override
  ConsumerState<_ProducerSheetBody> createState() => _ProducerSheetBodyState();
}

class _ProducerSheetBodyState extends ConsumerState<_ProducerSheetBody> {
  List<SeriesCardDto> _items = const <SeriesCardDto>[];
  bool _loading = true;
  bool _failed = false;
  bool _hasMore = false;
  bool _loadingMore = false;
  int _page = 1;

  @override
  void initState() {
    super.initState();
    unawaited(_fetch(1));
  }

  Future<void> _fetch(int page) async {
    if (page == 1) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final CatalogPageDto result = await ref
          .read(bridgeProvider)
          .producerWorks(
            producerId: widget.producerId,
            producerName: widget.producerName,
            page: page,
          );
      if (!mounted) return;
      setState(() {
        _page = page;
        _hasMore = result.hasMore;
        _items = page == 1
            ? List<SeriesCardDto>.of(result.items)
            : <SeriesCardDto>[..._items, ...result.items];
        _loading = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    if (_loading) {
      return Center(
        child: Text(
          l10n.commonLoading,
          key: const ValueKey<String>('mobile-detail-producer-loading'),
          style: TextStyle(fontSize: 14, color: tokens.labelTertiary),
        ),
      );
    }
    if (_failed && _items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              l10n.errorTitle,
              style: TextStyle(fontSize: 14, color: tokens.labelTertiary),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 44,
              width: 120,
              child: Material(
                color: tokens.bgElevated,
                borderRadius: BorderRadius.circular(22),
                child: InkWell(
                  key: const ValueKey<String>('mobile-detail-producer-retry'),
                  borderRadius: BorderRadius.circular(22),
                  onTap: () => unawaited(_fetch(1)),
                  child: Center(
                    child: Text(
                      l10n.errorRetry,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Text(
          l10n.libraryEmpty,
          style: TextStyle(fontSize: 14, color: tokens.labelTertiary),
        ),
      );
    }
    return ListView.separated(
      key: const ValueKey<String>('mobile-detail-producer-sheet'),
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: _items.length + (_hasMore ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (BuildContext context, int index) {
        if (index >= _items.length) {
          return SizedBox(
            height: 44,
            child: Center(
              child: _loadingMore
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          tokens.accent,
                        ),
                      ),
                    )
                  : TextButton(
                      key: const ValueKey<String>(
                        'mobile-detail-producer-more',
                      ),
                      onPressed: () => unawaited(_fetch(_page + 1)),
                      child: Text(
                        l10n.commonLoadMore,
                        style: TextStyle(color: tokens.accent),
                      ),
                    ),
            ),
          );
        }
        final SeriesCardDto card = _items[index];
        return _SheetSeriesRow(
          rowKey: ValueKey<String>('mobile-detail-producer-${card.id}'),
          card: card,
          tokens: tokens,
          onTap: () => widget.onOpen(card.id),
        );
      },
    );
  }
}

class _SheetSeriesRow extends StatelessWidget {
  const _SheetSeriesRow({
    required this.rowKey,
    required this.card,
    required this.tokens,
    required this.onTap,
    this.badge,
  });

  final Key rowKey;
  final SeriesCardDto card;
  final String? badge;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: rowKey,
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 60,
              height: 80,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: ColoredBox(
                  color: tokens.bgElevated,
                  child: HomeProxyImage(
                    rawUrl: card.coverUrl,
                    fit: BoxFit.cover,
                    cacheWidth: 180,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    card.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: tokens.labelPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    badge ??
                        (card.upcoming
                            ? l10n.detailUpcoming
                            : l10n.detailTotalEpisodes(card.episodeCount)),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: tokens.labelSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: tokens.labelTertiary,
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Helpers
// -----------------------------------------------------------------------------

class _EpisodeRange {
  const _EpisodeRange(this.start, this.end);

  /// 0-based index of the first episode in the range.
  final int start;

  /// 0-based index one past the last episode in the range.
  final int end;
}
