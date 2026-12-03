// SPDX-License-Identifier: GPL-3.0-only
// Right-edge glass drawer listing a producer's works with pagination and retry.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import 'episode_grid.dart';

/// Paginated producer catalogue behind the hero's producer pill.
class ProducerDrawer extends ConsumerStatefulWidget {
  const ProducerDrawer({
    super.key,
    required this.producerId,
    required this.producerName,
    required this.onClose,
  });

  final String producerId;
  final String producerName;
  final VoidCallback onClose;

  @override
  ConsumerState<ProducerDrawer> createState() => _ProducerDrawerState();
}

class _ProducerDrawerState extends ConsumerState<ProducerDrawer> {
  final FocusNode _closeNode = FocusNode(debugLabel: 'producer-close');
  final FocusNode _firstWorkNode = FocusNode(
    debugLabel: 'producer-work-first',
  );
  final FocusNode _retryNode = FocusNode(debugLabel: 'producer-retry');
  int _generation = 0;
  bool _loading = true;
  String? _error;
  bool _hasMore = false;
  int _page = 1;
  List<SeriesCardDto> _works = const <SeriesCardDto>[];

  @override
  void initState() {
    super.initState();
    unawaited(_fetch(page: 1, replace: true));
  }

  @override
  void dispose() {
    // Bumps the generation so a response for a closed drawer is discarded.
    _generation++;
    _closeNode.dispose();
    _firstWorkNode.dispose();
    _retryNode.dispose();
    super.dispose();
  }

  Future<void> _fetch({required int page, required bool replace}) async {
    final generation = ++_generation;
    try {
      final result = await ref
          .read(bridgeProvider)
          .producerWorks(
            producerId: widget.producerId,
            producerName: widget.producerName,
            page: page,
          );
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = null;
        _page = page;
        _hasMore = result.hasMore;
        _works = replace
            ? List<SeriesCardDto>.of(result.items)
            : <SeriesCardDto>[..._works, ...result.items];
      });
      if (replace && _works.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // Only jump to row 1 while focus is still parked on the close pill
          // (or already on row 1): a slow page-1 answer must not yank focus
          // back from a row the user has since reached with DOWN.
          if (!mounted) return;
          if ((_closeNode.hasFocus || _firstWorkNode.hasFocus) &&
              _firstWorkNode.canRequestFocus) {
            _firstWorkNode.requestFocus();
          }
        });
      }
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
      if (_works.isEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _retryNode.canRequestFocus) {
            _retryNode.requestFocus();
          }
        });
      }
    }
  }

  void _retry() {
    setState(() {
      _loading = true;
      _error = null;
    });
    unawaited(_fetch(page: 1, replace: true));
  }

  void _loadMore() {
    if (_loading || !_hasMore) return;
    setState(() => _loading = true);
    unawaited(_fetch(page: _page + 1, replace: false));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    return LiquidGlassSurface(
      borderRadius: const BorderRadius.all(Radius.circular(26)),
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      l10n.actionProducerWorks,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        color: tokens.labelTertiary,
                      ),
                    ),
                    Text(
                      widget.producerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              DetailPill(
                key: const ValueKey<String>('producer-close'),
                label: l10n.commonClose,
                compact: true,
                focusNode: _closeNode,
                // Inert while the error branch is shown: only one autofocus
                // wins per scope, so the retry pill gets focus explicitly.
                autofocus: _error == null,
                onActivate: widget.onClose,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(child: _buildBody(l10n)),
        ],
      ),
    );
  }

  Widget _buildBody(AppLocalizations l10n) {
    final tokens = RedfruitTokens.of(context);
    if (_error != null && _works.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.errorTitle,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: tokens.labelPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _error!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: tokens.labelSecondary),
          ),
          const SizedBox(height: 12),
          DetailPill(
            key: const ValueKey<String>('producer-retry'),
            label: l10n.errorRetry,
            icon: Icons.refresh_rounded,
            focusNode: _retryNode,
            onActivate: _retry,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: _works.isEmpty
              ? Text(
                  _loading ? l10n.commonLoading : l10n.commonEmpty,
                  style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
                )
              : ListView.separated(
                  padding: EdgeInsets.zero,
                  itemCount: _works.length,
                  separatorBuilder: (BuildContext context, int index) =>
                      const SizedBox(height: 8),
                  itemBuilder: (BuildContext context, int index) {
                    final work = _works[index];
                    return _ProducerWorkRow(
                      key: ValueKey<String>('producer-work-${work.id}'),
                      work: work,
                      focusNode: index == 0 ? _firstWorkNode : null,
                      onOpen: () => context.push('/detail/${work.id}'),
                    );
                  },
                ),
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            l10n.errorTitle,
            style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
          ),
          const SizedBox(height: 6),
          DetailPill(
            key: const ValueKey<String>('producer-retry'),
            label: l10n.errorRetry,
            icon: Icons.refresh_rounded,
            onActivate: _retry,
          ),
        ] else if (_hasMore) ...<Widget>[
          const SizedBox(height: 8),
          DetailPill(
            key: const ValueKey<String>('producer-load-more'),
            label: l10n.commonLoadMore,
            icon: Icons.expand_more_rounded,
            onActivate: _loadMore,
          ),
        ] else if (_loading) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            l10n.commonLoading,
            style: TextStyle(fontSize: 13, color: tokens.labelTertiary),
          ),
        ],
      ],
    );
  }
}

class _ProducerWorkRow extends StatefulWidget {
  const _ProducerWorkRow({
    super.key,
    required this.work,
    required this.onOpen,
    this.focusNode,
  });

  final SeriesCardDto work;
  final VoidCallback onOpen;
  final FocusNode? focusNode;

  @override
  State<_ProducerWorkRow> createState() => _ProducerWorkRowState();
}

class _ProducerWorkRowState extends State<_ProducerWorkRow> {
  final FocusNode _ownedNode = FocusNode(debugLabel: 'producer-work');
  bool _focused = false;

  FocusNode get _node => widget.focusNode ?? _ownedNode;

  @override
  void dispose() {
    _ownedNode.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onOpen();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context, alignment: 0.4);
      },
      child: GestureDetector(
        onTap: widget.onOpen,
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
              _ProducerThumb(coverUrl: widget.work.coverUrl),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      widget.work.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: tokens.labelPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: <Widget>[
                        if (widget.work.badge.isNotEmpty)
                          DetailMetaPill(label: widget.work.badge),
                        DetailMetaPill(
                          label: l10n.detailTotalEpisodes(
                            widget.work.episodeCount,
                          ),
                        ),
                        if (widget.work.upcoming)
                          DetailMetaPill(label: l10n.detailUpcoming),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProducerThumb extends ConsumerWidget {
  const _ProducerThumb({required this.coverUrl});

  final String coverUrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = RedfruitTokens.of(context);
    return SizedBox(
      width: 56,
      height: 84,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: FutureBuilder<String>(
          future: ref.read(bridgeProvider).imageProxyUrl(rawHttpsUrl: coverUrl),
          builder: (BuildContext context, AsyncSnapshot<String> snapshot) {
            final url = snapshot.data;
            if (url == null || url.isEmpty) {
              return ColoredBox(color: tokens.bgGrouped);
            }
            return Image.network(
              url,
              fit: BoxFit.cover,
              cacheWidth: 168,
              errorBuilder: (BuildContext _, Object _, StackTrace? _) =>
                  ColoredBox(color: tokens.bgGrouped),
            );
          },
        ),
      ),
    );
  }
}
