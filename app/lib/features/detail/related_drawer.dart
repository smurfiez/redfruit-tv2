// SPDX-License-Identifier: GPL-3.0-only
// Right-edge glass drawer listing franchise seasons ordered by season number.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../core/session.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import 'episode_grid.dart';

/// Lists the franchise's other seasons with cover, upcoming badge and reserve.
class RelatedDrawer extends ConsumerStatefulWidget {
  const RelatedDrawer({
    super.key,
    required this.seriesId,
    required this.onClose,
  });

  final String seriesId;
  final VoidCallback onClose;

  @override
  ConsumerState<RelatedDrawer> createState() => _RelatedDrawerState();
}

class _RelatedDrawerState extends ConsumerState<RelatedDrawer> {
  final FocusNode _closeNode = FocusNode(debugLabel: 'related-close');
  final FocusNode _firstWorkNode = FocusNode(
    debugLabel: 'related-work-first',
  );
  final FocusNode _retryNode = FocusNode(debugLabel: 'related-retry');
  int _generation = 0;
  bool _loading = true;
  bool _failed = false;
  List<RelatedWorkDto> _works = const <RelatedWorkDto>[];
  final Set<String> _reserved = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_fetch());
  }

  @override
  void dispose() {
    // Bumps the generation so a late answer can never touch a closed drawer.
    _generation++;
    _closeNode.dispose();
    _firstWorkNode.dispose();
    _retryNode.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final generation = ++_generation;
    try {
      await ref.read(sessionProvider.notifier).restore();
      final works =
          await ref.read(bridgeProvider).relatedWorks(seriesId: widget.seriesId);
      if (!mounted || generation != _generation) return;
      final sorted = List<RelatedWorkDto>.of(works)
        ..sort((RelatedWorkDto a, RelatedWorkDto b) {
          final left = a.seasonNumber ?? (1 << 30);
          final right = b.seasonNumber ?? (1 << 30);
          return left.compareTo(right);
        });
      setState(() {
        _loading = false;
        _failed = false;
        _works = sorted;
      });
      if (_works.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // Only jump to row 1 while focus is still parked on the close pill
          // (or already on row 1): a slow answer must not yank focus back from
          // a row the user has since reached with DOWN.
          if (!mounted) return;
          if ((_closeNode.hasFocus || _firstWorkNode.hasFocus) &&
              _firstWorkNode.canRequestFocus) {
            _firstWorkNode.requestFocus();
          }
        });
      }
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _retryNode.canRequestFocus) {
          _retryNode.requestFocus();
        }
      });
    }
  }

  void _retry() {
    setState(() {
      _loading = true;
      _failed = false;
    });
    unawaited(_fetch());
  }

  Future<void> _reserve(RelatedWorkDto work) async {
    if (_reserved.contains(work.series.id)) return;
    final credentials = ref.read(sessionProvider).credentialsJson;
    if (credentials == null) {
      context.go('/account');
      return;
    }
    try {
      await ref
          .read(bridgeProvider)
          .reserveUpcoming(
            credentialsJson: credentials,
            seriesId: work.series.id,
          );
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() => _reserved.add(work.series.id));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final signedIn = ref.watch(sessionProvider).signedIn;

    return LiquidGlassSurface(
      borderRadius: const BorderRadius.all(Radius.circular(26)),
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  l10n.actionRelatedWorks,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: tokens.labelPrimary,
                  ),
                ),
              ),
              if (!_loading)
                DetailMetaPill(label: l10n.actionRelatedCount(_works.length)),
              const SizedBox(width: 8),
              DetailPill(
                key: const ValueKey<String>('related-close'),
                label: l10n.commonClose,
                compact: true,
                focusNode: _closeNode,
                // Inert while the error branch is shown: only one autofocus
                // wins per scope, so the retry pill gets focus explicitly.
                autofocus: !_failed,
                onActivate: widget.onClose,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(child: _buildBody(l10n, signedIn)),
        ],
      ),
    );
  }

  Widget _buildBody(AppLocalizations l10n, bool signedIn) {
    final tokens = RedfruitTokens.of(context);
    if (_loading) {
      return Text(
        l10n.commonLoading,
        style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
      );
    }
    if (_failed) {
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
          const SizedBox(height: 10),
          DetailPill(
            key: const ValueKey<String>('related-retry'),
            label: l10n.errorRetry,
            icon: Icons.refresh_rounded,
            focusNode: _retryNode,
            onActivate: _retry,
          ),
        ],
      );
    }
    if (_works.isEmpty) {
      return Text(
        l10n.commonEmpty,
        style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.zero,
      itemCount: _works.length,
      separatorBuilder: (BuildContext context, int index) =>
          const SizedBox(height: 8),
      itemBuilder: (BuildContext context, int index) {
        final work = _works[index];
        return _RelatedWorkRow(
          key: ValueKey<String>('related-work-${work.series.id}'),
          work: work,
          reserved: _reserved.contains(work.series.id),
          signedIn: signedIn,
          focusNode: index == 0 ? _firstWorkNode : null,
          onOpen: () => context.push('/detail/${work.series.id}'),
          onReserve: () => _reserve(work),
        );
      },
    );
  }
}

class _RelatedWorkRow extends StatefulWidget {
  const _RelatedWorkRow({
    super.key,
    required this.work,
    required this.reserved,
    required this.signedIn,
    required this.onOpen,
    required this.onReserve,
    this.focusNode,
  });

  final RelatedWorkDto work;
  final bool reserved;
  final bool signedIn;
  final VoidCallback onOpen;
  final VoidCallback onReserve;
  final FocusNode? focusNode;

  @override
  State<_RelatedWorkRow> createState() => _RelatedWorkRowState();
}

class _RelatedWorkRowState extends State<_RelatedWorkRow> {
  final FocusNode _ownedNode = FocusNode(debugLabel: 'related-work');
  final FocusNode _reserveNode = FocusNode(debugLabel: 'related-reserve');
  bool _focused = false;

  FocusNode get _node => widget.focusNode ?? _ownedNode;

  @override
  void dispose() {
    _ownedNode.dispose();
    _reserveNode.dispose();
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
    final season = widget.work.seasonNumber;
    final synopsis = widget.work.series.synopsis ?? '';
    final reserveLabel = widget.reserved
        ? l10n.detailReserved
        : (widget.signedIn ? l10n.detailReserve : l10n.detailSignInToReserve);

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
              _RelatedThumb(coverUrl: widget.work.series.coverUrl),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      widget.work.series.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: tokens.labelPrimary,
                      ),
                    ),
                    if (synopsis.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        synopsis,
                        key: ValueKey<String>(
                          'related-synopsis-${widget.work.series.id}',
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.25,
                          color: tokens.labelSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: <Widget>[
                        if (season != null)
                          DetailMetaPill(
                            label: l10n.detailSeasonNumber(season),
                          ),
                        if (widget.work.upcoming)
                          DetailMetaPill(label: l10n.detailUpcoming),
                      ],
                    ),
                  ],
                ),
              ),
              if (widget.work.upcoming)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: DetailPill(
                    key: ValueKey<String>(
                      'related-reserve-${widget.work.series.id}',
                    ),
                    label: reserveLabel,
                    icon: Icons.notifications_none_rounded,
                    compact: true,
                    focusNode: _reserveNode,
                    onActivate: widget.onReserve,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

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
