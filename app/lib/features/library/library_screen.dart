// SPDX-License-Identifier: GPL-3.0-only
// Library: Local (Drift) vs Account (cloud) tabs, favourites, history, reserves.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/playback_target.dart';
import '../../core/session.dart';
import '../../data/database.dart';
import '../../design/liquid_glass.dart';
import '../../design/proxy_image.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import '../app_shell.dart';
import 'library_controller.dart';

/// Tabbed Local/Account library.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  late final LibraryController _controller = LibraryController(
    ref.read(bridgeProvider),
    ref.read(databaseProvider),
  );

  /// True until the Account→Favourites shelf has placed the remote on its first
  /// card. A signed-in Library opens on Account, so the first thing the remote
  /// pad should reach is the first favourite, not the Local/Account toggle.
  bool _focusFirstFavorite = true;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    await _controller.loadLocal();
    await ref.read(sessionProvider.notifier).restore();
    if (!mounted) return;
    _controller.setCredentials(ref.read(sessionProvider).credentialsJson);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _openSeries(BuildContext context, String seriesId) =>
      context.push('/detail/$seriesId');

  Future<void> _openPlayer({
    required String title,
    required String seriesId,
    required String episodeId,
  }) async {
    await ref.read(sessionProvider.notifier).restore();
    if (!mounted) return;
    final PlaybackTarget target = await resolvePlaybackTarget(
      bridge: ref.read(bridgeProvider),
      database: ref.read(databaseProvider),
      credentialsJson: ref.read(sessionProvider).credentialsJson,
      seriesId: seriesId,
      title: title,
      episodeId: episodeId,
    );
    if (!mounted) return;
    context.push(
      playerRouteFor(
        seriesId: target.seriesId,
        episodeId: target.episodeId,
        startMs: target.startMs,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);

    ref.listen<SessionState>(sessionProvider, (SessionState? previous, SessionState next) {
      _controller.setCredentials(next.credentialsJson);
    });

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 18, 32, 22),
          child: ListenableBuilder(
            listenable: _controller,
            builder: (BuildContext context, Widget? child) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _header(l10n, tokens),
                const SizedBox(height: 14),
                Expanded(
                  child: _controller.scope == LibraryScope.local
                      ? _localPane(context, l10n)
                      : _accountPane(context, l10n),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(AppLocalizations l10n, RedfruitTokens tokens) {
    return Row(
      children: <Widget>[
        Text(
          l10n.navLibrary,
          style: TextStyle(
            fontSize: 32,
            fontWeight: FontWeight.w600,
            color: tokens.labelPrimary,
          ),
        ),
        const Spacer(),
        _SegmentToggle(
          segments: <_Segment>[
            _Segment(
              segmentKey: const ValueKey<String>('library-tab-local'),
              label: l10n.libraryLocal,
              selected: _controller.scope == LibraryScope.local,
              onSelect: () =>
                  unawaited(_controller.selectScope(LibraryScope.local)),
            ),
            _Segment(
              segmentKey: const ValueKey<String>('library-tab-account'),
              label: l10n.libraryAccountTab,
              selected: _controller.scope == LibraryScope.account,
              onSelect: () =>
                  unawaited(_controller.selectScope(LibraryScope.account)),
            ),
          ],
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Local
  // -------------------------------------------------------------------------

  Widget _localPane(BuildContext context, AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SubTabRow(
          segments: <_Segment>[
            _Segment(
              segmentKey: const ValueKey<String>('library-sub-favorites'),
              label: l10n.libraryFavorites,
              selected: _controller.localSection == LibraryLocalSection.favorites,
              onSelect: () => unawaited(
                _controller.selectLocalSection(LibraryLocalSection.favorites),
              ),
            ),
            _Segment(
              segmentKey: const ValueKey<String>('library-sub-history'),
              label: l10n.libraryWatchHistory,
              selected:
                  _controller.localSection == LibraryLocalSection.watchHistory,
              onSelect: () => unawaited(
                _controller.selectLocalSection(LibraryLocalSection.watchHistory),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Expanded(
          child: _controller.localSection == LibraryLocalSection.favorites
              ? _localFavorites(context, l10n)
              : _localHistory(context, l10n),
        ),
      ],
    );
  }

  Widget _localFavorites(BuildContext context, AppLocalizations l10n) {
    if (_controller.localLoading && _controller.localFavorites.isEmpty) {
      return _MessageCard(text: l10n.commonLoading);
    }
    if (_controller.localFailed) {
      return _ErrorCard(
        title: l10n.errorTitle,
        retryLabel: l10n.errorRetry,
        onRetry: () => unawaited(_controller.loadLocal()),
      );
    }
    if (_controller.localFavorites.isEmpty) {
      return _MessageCard(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('library-empty'),
      );
    }
    final List<LocalFavorite> rows = _controller.localFavorites;
    return _PosterGrid(
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int index) {
        final LocalFavorite row = rows[index];
        return _PosterCard(
          cardKey: ValueKey<String>('library-favorite-${row.seriesId}'),
          title: row.title,
          coverUrl: row.coverUrl,
          onOpen: () => _openSeries(context, row.seriesId),
          removeKey: ValueKey<String>('library-favorite-remove-${row.seriesId}'),
          removeLabel: l10n.commonClear,
          onRemove: () =>
              unawaited(_controller.removeLocalFavorite(row.seriesId)),
        );
      },
    );
  }

  Widget _localHistory(BuildContext context, AppLocalizations l10n) {
    if (_controller.localLoading && _controller.localHistory.isEmpty) {
      return _MessageCard(text: l10n.commonLoading);
    }
    if (_controller.localFailed) {
      return _ErrorCard(
        title: l10n.errorTitle,
        retryLabel: l10n.errorRetry,
        onRetry: () => unawaited(_controller.loadLocal()),
      );
    }
    if (_controller.localHistory.isEmpty) {
      return _MessageCard(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('library-empty'),
      );
    }
    final List<LocalHistoryData> rows = _controller.localHistory;
    return _PosterGrid(
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int index) {
        final LocalHistoryData row = rows[index];
        final String badge = row.episodeIndex > 0
            ? '${l10n.mobileEpisodeShort(row.episodeIndex)} · ${_mmss(row.positionMs)}'
            : '${l10n.libraryResumeBadge} · ${_mmss(row.positionMs)}';
        return _PosterCard(
          cardKey: ValueKey<String>('library-history-${row.seriesId}'),
          title: row.title,
          coverUrl: row.coverUrl,
          badgeLabel: badge,
          progress: row.durationMs > 0
              ? (row.positionMs / row.durationMs).clamp(0.0, 1.0)
              : null,
          onOpen: () => unawaited(
            _openPlayer(
              title: row.title,
              seriesId: row.seriesId,
              episodeId: row.episodeId,
            ),
          ),
          removeKey: ValueKey<String>('library-history-clear-${row.seriesId}'),
          removeLabel: l10n.commonClear,
          onRemove: () =>
              unawaited(_controller.clearLocalHistory(row.seriesId)),
        );
      },
    );
  }

  // -------------------------------------------------------------------------
  // Account
  // -------------------------------------------------------------------------

  Widget _accountPane(BuildContext context, AppLocalizations l10n) {
    if (!_controller.signedIn) {
      return Center(
        child: LiquidGlassSurface(
          padding: const EdgeInsets.all(36),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.lock_outline_rounded,
                size: 52,
                color: RedfruitTokens.of(context).labelSecondary,
              ),
              const SizedBox(height: 18),
              Text(
                l10n.librarySignInPrompt,
                key: const ValueKey<String>('library-signin-prompt'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w500,
                  color: RedfruitTokens.of(context).labelPrimary,
                ),
              ),
              const SizedBox(height: 24),
              _MiniAction(
                key: const ValueKey<String>('library-signin-cta'),
                label: l10n.commonSignIn,
                icon: Icons.login_rounded,
                prominent: true,
                onPressed: () => context.go('/account'),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SubTabRow(
          segments: <_Segment>[
            _Segment(
              segmentKey: const ValueKey<String>('library-sub-favorites'),
              label: l10n.libraryFavorites,
              selected:
                  _controller.accountSection == LibraryAccountSection.favorites,
              onSelect: () => unawaited(
                _controller.selectAccountSection(
                  LibraryAccountSection.favorites,
                ),
              ),
            ),
            _Segment(
              segmentKey: const ValueKey<String>('library-sub-cloud-history'),
              label: l10n.libraryCloudHistory,
              selected: _controller.accountSection ==
                  LibraryAccountSection.cloudHistory,
              onSelect: () => unawaited(
                _controller.selectAccountSection(
                  LibraryAccountSection.cloudHistory,
                ),
              ),
            ),
            _Segment(
              segmentKey: const ValueKey<String>('library-sub-reservations'),
              label: l10n.libraryReservations,
              selected: _controller.accountSection ==
                  LibraryAccountSection.reservations,
              onSelect: () => unawaited(
                _controller.selectAccountSection(
                  LibraryAccountSection.reservations,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Expanded(child: _accountContent(context, l10n)),
      ],
    );
  }

  Widget _accountContent(BuildContext context, AppLocalizations l10n) {
    if (_controller.cloudFailed) {
      return _ErrorCard(
        title: l10n.errorTitle,
        retryLabel: l10n.errorRetry,
        onRetry: () => unawaited(_controller.refresh()),
      );
    }
    if (_controller.cloudLoading) {
      return _MessageCard(text: l10n.commonLoading);
    }
    switch (_controller.accountSection) {
      case LibraryAccountSection.favorites:
        return _cloudFavorites(context, l10n);
      case LibraryAccountSection.cloudHistory:
        return _cloudHistory(context, l10n);
      case LibraryAccountSection.reservations:
        return _reservations(context, l10n);
    }
  }

  Widget _cloudFavorites(BuildContext context, AppLocalizations l10n) {
    final List<SeriesCardDto> rows = _controller.cloudFavorites;
    if (rows.isEmpty) {
      return _MessageCard(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('library-empty'),
      );
    }
    // Consume the one-shot focus request so switching Local→Account later does
    // not yank the remote off the toggle the user just activated.
    final bool autofocusFirst = _focusFirstFavorite;
    if (autofocusFirst) {
      _focusFirstFavorite = false;
    }
    return _PosterGrid(
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int index) {
        final SeriesCardDto row = rows[index];
        return _PosterCard(
          cardKey: ValueKey<String>('library-cloud-favorite-${row.id}'),
          title: row.title,
          coverUrl: row.coverUrl,
          autofocus: autofocusFirst && index == 0,
          onOpen: () => _openSeries(context, row.id),
        );
      },
    );
  }

  Widget _cloudHistory(BuildContext context, AppLocalizations l10n) {
    final List<CloudProgressDto> rows = _controller.cloudHistory;
    if (rows.isEmpty) {
      return _MessageCard(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('library-empty'),
      );
    }
    return _PosterGrid(
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int index) {
        final CloudProgressDto row = rows[index];
        return _PosterCard(
          cardKey: ValueKey<String>('library-cloud-history-${row.seriesId}'),
          title: row.title.isNotEmpty ? row.title : row.seriesId,
          coverUrl: row.coverUrl,
          badgeLabel: '${l10n.mobileEpisodeShort(row.vidIndex + 1)} · ${_mmss(row.currentPlayMs)}',
          progress: row.totalMs > 0
              ? (row.currentPlayMs / row.totalMs).clamp(0.0, 1.0)
              : null,
          onOpen: () => unawaited(
            _openPlayer(
              title: row.title.isNotEmpty ? row.title : row.seriesId,
              seriesId: row.seriesId,
              episodeId: row.episodeId,
            ),
          ),
        );
      },
    );
  }

  Widget _reservations(BuildContext context, AppLocalizations l10n) {
    final List<SeriesCardDto> rows = _controller.cloudReservations;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            _MiniAction(
              key: const ValueKey<String>('library-filter-online'),
              label: l10n.libraryOnline,
              selected: _controller.reservationsOnline,
              onPressed: () => unawaited(_controller.setReservationsOnline(true)),
            ),
            const SizedBox(width: 10),
            _MiniAction(
              key: const ValueKey<String>('library-filter-upcoming'),
              label: l10n.libraryUpcoming,
              selected: !_controller.reservationsOnline,
              onPressed: () =>
                  unawaited(_controller.setReservationsOnline(false)),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Expanded(
          child: rows.isEmpty
              ? _MessageCard(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('library-empty'),
      )
              : _PosterGrid(
                  itemCount: rows.length,
                  itemBuilder: (BuildContext context, int index) {
                    final SeriesCardDto row = rows[index];
                    return _PosterCard(
                      cardKey:
                          ValueKey<String>('library-reservation-${row.id}'),
                      title: row.title,
                      coverUrl: row.coverUrl,
                      onOpen: () => _openSeries(context, row.id),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Formatting
// ---------------------------------------------------------------------------

String _mmss(int ms) {
  final int seconds = ms <= 0 ? 0 : ms ~/ 1000;
  final String minutes = (seconds ~/ 60).toString().padLeft(2, '0');
  final String rest = (seconds % 60).toString().padLeft(2, '0');
  return '$minutes:$rest';
}

// ---------------------------------------------------------------------------
// Segments
// ---------------------------------------------------------------------------

class _Segment {
  const _Segment({
    required this.segmentKey,
    required this.label,
    required this.selected,
    required this.onSelect,
  });

  final Key segmentKey;
  final String label;
  final bool selected;
  final VoidCallback onSelect;
}

/// The Local / Account toggle in the header.
class _SegmentToggle extends StatelessWidget {
  const _SegmentToggle({required this.segments});

  final List<_Segment> segments;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassSurface(
      borderRadius: const BorderRadius.all(Radius.circular(30)),
      padding: const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final _Segment segment in segments)
            _SegmentButton(segment: segment, large: true),
        ],
      ),
    );
  }
}

/// The sub-tab row inside one scope.
class _SubTabRow extends StatelessWidget {
  const _SubTabRow({required this.segments});

  final List<_Segment> segments;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        for (final _Segment segment in segments) ...<Widget>[
          _SegmentButton(segment: segment, large: false),
          const SizedBox(width: 10),
        ],
      ],
    );
  }
}

class _SegmentButton extends StatefulWidget {
  const _SegmentButton({required this.segment, required this.large});

  final _Segment segment;
  final bool large;

  @override
  State<_SegmentButton> createState() => _SegmentButtonState();
}

class _SegmentButtonState extends State<_SegmentButton> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.segment.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final bool selected = widget.segment.selected;
    return Focus(
      key: widget.segment.segmentKey,
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: widget.segment.onSelect,
        child: AnimatedContainer(
          duration:
              disableAnimations ? Duration.zero : const Duration(milliseconds: 150),
          padding: EdgeInsets.symmetric(
            horizontal: widget.large ? 22 : 18,
            vertical: widget.large ? 10 : 8,
          ),
          decoration: BoxDecoration(
            color: selected ? tokens.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: _focused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Text(
            widget.segment.label,
            style: TextStyle(
              fontSize: widget.large ? 17 : 15,
              fontWeight: FontWeight.w600,
              color: selected ? tokens.accentOnFill : tokens.labelSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Content widgets
// ---------------------------------------------------------------------------

class _PosterGrid extends StatelessWidget {
  const _PosterGrid({required this.itemCount, required this.itemBuilder});

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.only(top: 2, bottom: 12, right: 6),
      // No off-screen cache. Every extra row here is another full-size poster
      // decoded and held as a bitmap (~8 MB each on a 1.6 GB TV), and the
      // covers arrive over the network anyway, so building rows only as the
      // remote reaches them keeps peak memory bounded.
      cacheExtent: 0,
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 200,
        mainAxisExtent: 288,
        crossAxisSpacing: 8,
        mainAxisSpacing: 10,
      ),
      itemCount: itemCount,
      // Focus animations repaint only their own card, so a burst of new
      // posters never forces the whole grid's layer through the raster thread.
      itemBuilder: (BuildContext context, int index) =>
          RepaintBoundary(child: itemBuilder(context, index)),
    );
  }
}

class _PosterCard extends StatelessWidget {
  const _PosterCard({
    required this.cardKey,
    required this.title,
    required this.coverUrl,
    required this.onOpen,
    this.removeKey,
    this.removeLabel,
    this.onRemove,
    this.badgeLabel,
    this.progress,
    this.autofocus = false,
  });

  final Key cardKey;
  final String title;
  final String coverUrl;
  final VoidCallback onOpen;
  final Key? removeKey;
  final String? removeLabel;
  final VoidCallback? onRemove;
  final String? badgeLabel;
  final double? progress;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final double? progress = this.progress;
    return Padding(
      padding: const EdgeInsets.all(4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: _FocusArea(
              areaKey: cardKey,
              autofocus: autofocus,
              onTap: onOpen,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  _PosterImage(rawUrl: coverUrl),
                  if (badgeLabel != null && badgeLabel!.isNotEmpty)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          child: Text(
                            badgeLabel!,
                            style: const TextStyle(
                              fontSize: RedfruitTokens.tvCaption,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (progress != null && progress > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: SizedBox(
                        height: 3,
                        child: ColoredBox(
                          color: Colors.black45,
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: progress.clamp(0.0, 1.0),
                            child: ColoredBox(color: tokens.accent),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: RedfruitTokens.tvBodyMedium,
              fontWeight: FontWeight.w500,
              color: tokens.labelPrimary,
            ),
          ),
          if (onRemove != null) ...<Widget>[
            const SizedBox(height: 4),
            // 36 dp: 12 dp vertical padding + 4 dp border + 18.75 dp for the
            // 15 sp label. The poster above is `Expanded`, so this only takes
            // cover height on download cards.
            SizedBox(
              height: 36,
              child: _MiniAction(
                key: removeKey,
                label: removeLabel,
                icon: Icons.remove_circle_outline_rounded,
                onPressed: onRemove!,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FocusArea extends StatefulWidget {
  const _FocusArea({
    required this.areaKey,
    required this.child,
    required this.onTap,
    this.autofocus = false,
  });

  final Key areaKey;
  final Widget child;
  final VoidCallback onTap;

  /// Places the remote on this area as soon as it mounts. Used for the first
  /// Account→Favourites poster, so a signed-in Library opens with the D-pad
  /// already on the shelf instead of the Local/Account toggle.
  final bool autofocus;

  @override
  State<_FocusArea> createState() => _FocusAreaState();
}

class _FocusAreaState extends State<_FocusArea> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  /// The shell's content-focus registry, so `DOWN` from the nav bar and Back
  /// from a detail page can return the remote to the card it left.
  AppShellFocus? _shell;

  /// Focus requests left for [widget.autofocus]. The grid is built while the
  /// cloud shelf is still loading, so a single request can land on a bare
  /// FocusScope before this card has a context; a few spaced retries make the
  /// first favourite win the race without fighting a remote that has already
  /// been used.
  int _autofocusAttempts = 0;
  static const int _maxAutofocusAttempts = 12;

  @override
  void initState() {
    super.initState();
    if (widget.autofocus) _scheduleAutofocus();
  }

  void _scheduleAutofocus() {
    if (!mounted || _autofocusAttempts >= _maxAutofocusAttempts) return;
    _autofocusAttempts++;
    Future<void>.delayed(const Duration(milliseconds: 120), () {
      if (!mounted || _node.hasPrimaryFocus) return;
      final FocusNode? primary = FocusManager.instance.primaryFocus;
      // Only claim focus while the remote is nowhere specific (the root node or
      // the bare content scope): never steal it from a real control.
      if (primary != null && primary is! FocusScopeNode && primary.context != null) {
        return;
      }
      _node.requestFocus();
      if (!_node.hasPrimaryFocus) _scheduleAutofocus();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shell = AppShellFocus.maybeOf(context);
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Focus(
      key: widget.areaKey,
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) _shell?.registerContentFocus(_node);
      },
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration:
              disableAnimations ? Duration.zero : const Duration(milliseconds: 150),
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _focused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
            color: _focused ? tokens.bgElevated : Colors.transparent,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// One poster in the Library grid.
///
/// Delegates to [ProxyImage] so the cover URL is resolved once and the image is
/// sampled with [FilterQuality.low]; Skia's default mipmapped sampling made a
/// cold grid of 10+ new covers stall the TV for up to two seconds.
class _PosterImage extends StatelessWidget {
  const _PosterImage({required this.rawUrl});

  final String rawUrl;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return ProxyImage(
      rawUrl: rawUrl,
      cacheWidth: 200,
      placeholder: (BuildContext context) => ColoredBox(
        color: tokens.bgGrouped,
        child: Center(
          child: Icon(
            Icons.movie_outlined,
            size: 26,
            color: tokens.labelTertiary,
          ),
        ),
      ),
    );
  }
}

class _MiniAction extends StatefulWidget {
  const _MiniAction({
    super.key,
    required this.onPressed,
    this.label,
    this.icon,
    this.prominent = false,
    this.selected = false,
  });

  final VoidCallback onPressed;
  final String? label;
  final IconData? icon;
  final bool prominent;
  final bool selected;

  @override
  State<_MiniAction> createState() => _MiniActionState();
}

class _MiniActionState extends State<_MiniAction> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onPressed();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final bool filled = widget.prominent || widget.selected;
    final Color foreground =
        widget.prominent ? tokens.accentOnFill : (widget.selected ? tokens.accentOnFill : tokens.labelPrimary);
    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration:
              disableAnimations ? Duration.zero : const Duration(milliseconds: 150),
          padding: EdgeInsets.symmetric(
            horizontal: widget.prominent ? 24 : 14,
            vertical: widget.prominent ? 13 : 6,
          ),
          decoration: BoxDecoration(
            color: filled ? tokens.accent : tokens.bgElevated,
            borderRadius: BorderRadius.circular(30),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (widget.icon != null)
                Icon(widget.icon, size: widget.prominent ? 20 : 18, color: foreground),
              if (widget.icon != null && widget.label != null)
                const SizedBox(width: 6),
              if (widget.label != null)
                Text(
                  widget.label!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: widget.prominent ? 17 : RedfruitTokens.tvLabelMedium,
                    fontWeight: FontWeight.w600,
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

class _MessageCard extends StatelessWidget {
  const _MessageCard({required this.text, this.messageKey});

  final String text;
  final Key? messageKey;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Center(
      child: LiquidGlassSurface(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: Text(
          text,
          key: messageKey,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w500,
            color: tokens.labelSecondary,
          ),
        ),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({
    required this.title,
    required this.retryLabel,
    required this.onRetry,
  });

  final String title;
  final String retryLabel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Center(
      child: LiquidGlassSurface(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.error_outline_rounded,
              size: 48,
              color: tokens.accent,
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
            const SizedBox(height: 20),
            _MiniAction(
              key: const ValueKey<String>('library-retry'),
              label: retryLabel,
              icon: Icons.refresh_rounded,
              prominent: true,
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}
