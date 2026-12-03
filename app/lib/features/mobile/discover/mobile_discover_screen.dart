// SPDX-License-Identifier: GPL-3.0-only
// Phone Discover: server-defined genre and detail filter rails over the grid.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/bridge.dart';
import '../../../core/haptics.dart';
import '../../../design/mobile/mobile_poster_card.dart';
import '../../../design/theme_tokens.dart';
import '../../../l10n/app_localizations.dart';
import '../../discover/discover_controller.dart';

/// The Discover branch of the phone shell.
///
/// The header (title, genre rail and detail filter rows) is pinned above a
/// pull-to-refresh grid that glides behind the floating glass tab bar.
class MobileDiscoverScreen extends ConsumerStatefulWidget {
  const MobileDiscoverScreen({super.key});

  @override
  ConsumerState<MobileDiscoverScreen> createState() =>
      _MobileDiscoverScreenState();
}

class _MobileDiscoverScreenState extends ConsumerState<MobileDiscoverScreen> {
  /// Distance from the end of the grid that triggers the next page.
  static const double _loadMoreThreshold = 900;

  final ScrollController _scroll = ScrollController();

  late final DiscoverController _controller = ref.read(
    discoverControllerProvider.notifier,
  );

  bool _loadMoreScheduled = false;

  @override
  void initState() {
    super.initState();
    _controller.attach();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _controller.detach();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.maxScrollExtent - position.pixels > _loadMoreThreshold) return;
    final DiscoverState state = ref.read(discoverControllerProvider);
    if (state.status != DiscoverStatus.ready) return;
    if (!state.hasMore || state.loadingMore || state.loadMoreFailed) return;
    unawaited(_controller.loadMore());
  }

  Future<void> _refresh() => _controller.refresh();

  /// Deferred check so a first page shorter than the viewport still paginates.
  void _scheduleLoadMoreIfNeeded(int index, int count) {
    if (index < count - 6 || _loadMoreScheduled) return;
    _loadMoreScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMoreScheduled = false;
      if (!mounted) return;
      _onScroll();
    });
  }

  void _selectFilter(String groupType, String? optionId) {
    AppHaptics.selection();
    unawaited(_controller.selectFilter(groupType, optionId));
  }

  void _openDetail(SeriesCardDto card) {
    AppHaptics.light();
    context.push('/detail/${card.id}');
  }

  @override
  Widget build(BuildContext context) {
    final DiscoverState state = ref.watch(discoverControllerProvider);
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _DiscoverHeader(
              title: l10n.navDiscover,
              state: state,
              onSelectFilter: _selectFilter,
            ),
            Expanded(
              child: RefreshIndicator(
                color: tokens.accent,
                backgroundColor: tokens.bgElevated,
                onRefresh: _refresh,
                child: _buildBody(context, state),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, DiscoverState state) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final cards = state.items;

    if (state.status == DiscoverStatus.loading && cards.isEmpty) {
      return _PullableMessage(
        child: Padding(
          padding: const EdgeInsets.only(top: 72),
          child: Center(child: CircularProgressIndicator(color: tokens.accent)),
        ),
      );
    }

    if (state.status == DiscoverStatus.error && cards.isEmpty) {
      return _PullableMessage(
        child: _CenteredNote(
          title: l10n.errorTitle,
          body: state.errorMessage,
          actionLabel: l10n.errorRetry,
          actionKey: const ValueKey<String>('mobile-discover-retry'),
          onAction: () => unawaited(_controller.retry()),
        ),
      );
    }

    if (cards.isEmpty) {
      return _PullableMessage(
        child: _CenteredNote(title: l10n.commonEmpty, body: null),
      );
    }

    return GridView.builder(
      key: const ValueKey<String>('mobile-discover-grid'),
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 4, 16, bottomInset + 96),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 0.56,
        crossAxisSpacing: 10,
        mainAxisSpacing: 14,
      ),
      itemCount: cards.length,
      itemBuilder: (BuildContext context, int index) {
        final SeriesCardDto card = cards[index];
        _scheduleLoadMoreIfNeeded(index, cards.length);
        // The 0.56 cell is a few points shorter than the fixed 2:3 poster plus
        // its two-line caption; let it paint into the 14 pt row gap instead of
        // raising a RenderFlex overflow.
        return MobilePosterCard(
          key: ValueKey<String>('mobile-discover-card-${card.id}'),
          card: card,
          onTap: () => _openDetail(card),
        );
      },
    );
  }
}

/// Large iOS title plus one rail per server-defined filter row. Pinned.
class _DiscoverHeader extends StatelessWidget {
  const _DiscoverHeader({
    required this.title,
    required this.state,
    required this.onSelectFilter,
  });

  final String title;
  final DiscoverState state;
  final void Function(String groupType, String? optionId) onSelectFilter;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final genre = state.genreGroup;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.bgBase,
        border: Border(bottom: BorderSide(color: tokens.separator)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(
              title,
              key: const ValueKey<String>('mobile-discover-title'),
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
                color: tokens.labelPrimary,
              ),
            ),
          ),
          _ChipRail(
            children: <Widget>[
              _CatalogPill(
                key: const ValueKey<String>('mobile-discover-genre-all'),
                label: l10n.discoverAllTypes,
                selected: state.selectedOption('genre') == null,
                onTap: () => onSelectFilter('genre', null),
                compact: true,
              ),
              for (final option in genre?.options ?? const <DiscoverFilterOptionDto>[])
                _CatalogPill(
                  key: ValueKey<String>(
                    'mobile-discover-genre-${option.id}',
                  ),
                  label: option.label,
                  selected: state.selectedOption('genre') == option.id,
                  onTap: () => onSelectFilter('genre', option.id),
                  compact: true,
                ),
            ],
          ),
          for (final group in state.detailGroups)
            _ChipRail(
              children: <Widget>[
                _CatalogPill(
                  key: ValueKey<String>(
                    'mobile-discover-filter-${group.groupType}-all',
                  ),
                  label: l10n.discoverAll,
                  selected: state.selectedOption(group.groupType) == null,
                  onTap: () => onSelectFilter(group.groupType, null),
                  compact: true,
                ),
                for (final option in group.options)
                  _CatalogPill(
                    key: ValueKey<String>(
                      'mobile-discover-filter-${group.groupType}-${option.id}',
                    ),
                    label: option.label,
                    selected: state.selectedOption(group.groupType) == option.id,
                    onTap: () => onSelectFilter(group.groupType, option.id),
                    compact: true,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Horizontally scrolling row of pills with the side gutters baked in.
class _ChipRail extends StatelessWidget {
  const _ChipRail({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        children: <Widget>[
          for (int i = 0; i < children.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: 8),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// A 44 pt tall selectable pill used by every filter rail.
class _CatalogPill extends StatelessWidget {
  const _CatalogPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16),
          decoration: BoxDecoration(
            color: selected ? tokens.accent : tokens.bgGrouped,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: selected ? tokens.accent : tokens.separator,
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 13 : 14,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? tokens.accentOnFill : tokens.labelSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// A centred note that still scrolls, so pull-to-refresh stays available.
class _PullableMessage extends StatelessWidget {
  const _PullableMessage({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: child,
          ),
        );
      },
    );
  }
}

class _CenteredNote extends StatelessWidget {
  const _CenteredNote({
    required this.title,
    required this.body,
    this.actionLabel,
    this.actionKey,
    this.onAction,
  });

  final String title;
  final String? body;
  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
            if (body != null && body!.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                body!,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
              ),
            ],
            if (onAction != null) ...<Widget>[
              const SizedBox(height: 18),
              SizedBox(
                height: 44,
                child: FilledButton(
                  key: actionKey,
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: tokens.accentOnFill,
                    minimumSize: const Size(44, 44),
                  ),
                  onPressed: onAction,
                  child: Text(actionLabel ?? ''),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
