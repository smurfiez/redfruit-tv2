// SPDX-License-Identifier: GPL-3.0-only
// Phone Library: Local (Drift) favourites and history beside the signed-in
// cloud favourites, cloud history and reservations. Local rows are never
// merged with cloud rows, so signing out can never blank the device library.

import 'dart:async';

import 'package:flutter/cupertino.dart'
    show
        CupertinoActionSheet,
        CupertinoActionSheetAction,
        CupertinoSlidingSegmentedControl,
        showCupertinoModalPopup;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/bridge.dart';
import '../../../core/favorite_revision.dart';
import '../../../core/haptics.dart';
import '../../../core/playback_target.dart';
import '../../../core/session.dart';
import '../../../data/database.dart';
import '../../../design/liquid_glass.dart';
import '../../../design/mobile/mobile_poster_card.dart';
import '../../../design/theme_tokens.dart';
import '../../../di.dart';
import '../../../l10n/app_localizations.dart';
import '../../home/home_hero_card.dart';
import '../../library/library_controller.dart';

/// Bottom bar band reserved by the phone shell (inset + 8 + 62 pt capsule).
double _tabBarInset(BuildContext context) =>
    MediaQuery.paddingOf(context).bottom + 8 + 62;

/// The Library branch of the phone shell.
class MobileLibraryScreen extends ConsumerStatefulWidget {
  const MobileLibraryScreen({super.key});

  @override
  ConsumerState<MobileLibraryScreen> createState() =>
      _MobileLibraryScreenState();
}

class _MobileLibraryScreenState extends ConsumerState<MobileLibraryScreen> {
  late final LibraryController _controller = LibraryController(
    ref.read(bridgeProvider),
    ref.read(databaseProvider),
  );

  /// Rows dismissed in this session, hidden before the Drift reload lands so a
  /// [Dismissible] is never asked to rebuild a widget that is already gone.
  final Set<String> _dismissedHistory = <String>{};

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

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  void _openSeries(String seriesId) => context.push('/detail/$seriesId');

  Future<void> _openPlayer(LocalHistoryData row) async {
    await ref.read(sessionProvider.notifier).restore();
    if (!mounted) return;
    final PlaybackTarget target = await resolvePlaybackTarget(
      bridge: ref.read(bridgeProvider),
      database: ref.read(databaseProvider),
      credentialsJson: ref.read(sessionProvider).credentialsJson,
      seriesId: row.seriesId,
      title: row.title,
      episodeId: row.episodeId,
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

  Future<void> _openCloudPlayer(CloudProgressDto row) async {
    await ref.read(sessionProvider.notifier).restore();
    if (!mounted) return;
    final PlaybackTarget target = await resolvePlaybackTarget(
      bridge: ref.read(bridgeProvider),
      database: ref.read(databaseProvider),
      credentialsJson: ref.read(sessionProvider).credentialsJson,
      seriesId: row.seriesId,
      title: row.title.isNotEmpty ? row.title : row.seriesId,
      episodeId: row.episodeId,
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

  Future<void> _confirmRemoveFavorite(LocalFavorite row) async {
    final l10n = AppLocalizations.of(context);
    final bool? confirmed = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (BuildContext sheetContext) => CupertinoActionSheet(
        title: Text(row.title),
        actions: <Widget>[
          CupertinoActionSheetAction(
            key: ValueKey<String>('mobile-library-remove-${row.seriesId}'),
            isDestructiveAction: true,
            onPressed: () => Navigator.of(sheetContext).pop(true),
            child: Text(l10n.mobileDelete),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          key: const ValueKey<String>('mobile-library-remove-cancel'),
          onPressed: () => Navigator.of(sheetContext).pop(false),
          child: Text(l10n.commonCancel),
        ),
      ),
    );
    if (confirmed != true) return;
    AppHaptics.medium();
    await _controller.removeLocalFavorite(row.seriesId);
  }

  Future<void> _deleteHistory(String seriesId) async {
    AppHaptics.light();
    setState(() => _dismissedHistory.add(seriesId));
    await _controller.clearLocalHistory(seriesId);
    if (!mounted) return;
    // If the Drift delete failed the row comes back on the next reload.
    setState(() => _dismissedHistory.remove(seriesId));
  }

  void _selectScope(LibraryScope? scope) {
    if (scope == null) return;
    AppHaptics.selection();
    unawaited(_controller.selectScope(scope));
  }

  void _selectLocalSection(LibraryLocalSection section) {
    AppHaptics.selection();
    unawaited(_controller.selectLocalSection(section));
  }

  void _selectAccountSection(LibraryAccountSection section) {
    AppHaptics.selection();
    unawaited(_controller.selectAccountSection(section));
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);

    ref.listen<SessionState>(sessionProvider, (
      SessionState? previous,
      SessionState next,
    ) {
      _controller.setCredentials(next.credentialsJson);
    });
    // A favourite toggled on the reels, the detail page or the player HUD
    // rewrites the Drift rows; re-read them so the grid never goes stale.
    ref.listen<int>(favoriteRevisionProvider, (int? previous, int next) {
      unawaited(_controller.loadLocal());
    });

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _header(l10n, tokens),
              const SizedBox(height: 10),
              CupertinoSlidingSegmentedControl<LibraryScope>(
                key: const ValueKey<String>('mobile-library-scope'),
                groupValue: _controller.scope,
                backgroundColor: tokens.bgGrouped,
                thumbColor: tokens.bgElevated,
                onValueChanged: _selectScope,
                children: <LibraryScope, Widget>{
                  LibraryScope.local: _segmentLabel(
                    l10n.libraryLocal,
                    tokens,
                    _controller.scope == LibraryScope.local,
                  ),
                  LibraryScope.account: _segmentLabel(
                    l10n.libraryAccountTab,
                    tokens,
                    _controller.scope == LibraryScope.account,
                  ),
                },
              ),
              const SizedBox(height: 12),
              Expanded(
                child: ListenableBuilder(
                  listenable: _controller,
                  builder: (BuildContext context, Widget? child) =>
                      _controller.scope == LibraryScope.local
                      ? _localPane(l10n, tokens)
                      : _accountPane(l10n, tokens),
                ),
              ),
              SizedBox(height: _tabBarInset(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(AppLocalizations l10n, RedfruitTokens tokens) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            l10n.navLibrary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              color: tokens.labelPrimary,
            ),
          ),
        ),
        _NavCircleButton(
          buttonKey: const ValueKey<String>('mobile-nav-account'),
          icon: Icons.person_rounded,
          label: l10n.navAccount,
          tokens: tokens,
          onTap: () => context.push('/account'),
        ),
        const SizedBox(width: 8),
        _NavCircleButton(
          buttonKey: const ValueKey<String>('mobile-nav-settings'),
          icon: Icons.settings_rounded,
          label: l10n.navSettings,
          tokens: tokens,
          onTap: () => context.push('/settings'),
        ),
      ],
    );
  }

  Widget _segmentLabel(String text, RedfruitTokens tokens, bool selected) {
    return Padding(
      // 13 pt text + 2x14 keeps the segment at the 44 pt HIG hit height.
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: tokens.labelPrimary,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Local pane
  // ---------------------------------------------------------------------------

  Widget _localPane(AppLocalizations l10n, RedfruitTokens tokens) {
    final Widget body;
    if (_controller.localLoading &&
        _controller.localFavorites.isEmpty &&
        _controller.localHistory.isEmpty) {
      body = _Message(text: l10n.commonLoading, tokens: tokens);
    } else if (_controller.localFailed) {
      body = _ErrorCard(
        title: l10n.errorTitle,
        retryLabel: l10n.errorRetry,
        tokens: tokens,
        onRetry: () => unawaited(_controller.loadLocal()),
      );
    } else if (_controller.localSection == LibraryLocalSection.favorites) {
      body = _localFavorites(l10n, tokens);
    } else {
      body = _localHistory(l10n, tokens);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _ChipStrip(
          children: <Widget>[
            _FilterChip(
              chipKey: const ValueKey<String>('mobile-library-local-favorites'),
              label: l10n.libraryFavorites,
              selected:
                  _controller.localSection == LibraryLocalSection.favorites,
              tokens: tokens,
              onTap: () => _selectLocalSection(LibraryLocalSection.favorites),
            ),
            _FilterChip(
              chipKey: const ValueKey<String>('mobile-library-local-history'),
              label: l10n.libraryWatchHistory,
              selected:
                  _controller.localSection == LibraryLocalSection.watchHistory,
              tokens: tokens,
              onTap: () =>
                  _selectLocalSection(LibraryLocalSection.watchHistory),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(child: body),
      ],
    );
  }

  Widget _localFavorites(AppLocalizations l10n, RedfruitTokens tokens) {
    final rows = _controller.localFavorites;
    if (rows.isEmpty) {
      return _Message(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('mobile-library-empty'),
        tokens: tokens,
      );
    }
    return GridView.builder(
      key: const ValueKey<String>('mobile-library-favorites-grid'),
      padding: const EdgeInsets.only(bottom: 12),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 16,
        crossAxisSpacing: 12,
        childAspectRatio: 0.5,
      ),
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int index) {
        final LocalFavorite row = rows[index];
        return _FavoriteTile(
          tileKey: ValueKey<String>('mobile-library-favorite-${row.seriesId}'),
          title: row.title,
          coverUrl: row.coverUrl,
          episodeCount: row.episodeCount,
          tokens: tokens,
          onTap: () => _openSeries(row.seriesId),
          onLongPress: () => unawaited(_confirmRemoveFavorite(row)),
        );
      },
    );
  }

  Widget _localHistory(AppLocalizations l10n, RedfruitTokens tokens) {
    final rows = _controller.localHistory
        .where((row) => !_dismissedHistory.contains(row.seriesId))
        .toList(growable: false);
    if (rows.isEmpty) {
      return _Message(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('mobile-library-empty'),
        tokens: tokens,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 12),
      itemCount: rows.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (BuildContext context, int index) {
        final LocalHistoryData row = rows[index];
        return Dismissible(
          key: ValueKey<String>(
            'mobile-library-history-dismiss-${row.seriesId}',
          ),
          direction: DismissDirection.endToStart,
          background: _DismissBackground(tokens: tokens),
          onDismissed: (_) => unawaited(_deleteHistory(row.seriesId)),
          child: _HistoryRow(
            rowKey: ValueKey<String>('mobile-library-history-${row.seriesId}'),
            title: row.title,
            coverUrl: row.coverUrl,
            episodeLabel: l10n.mobileEpisodeShort(
              row.episodeIndex > 0 ? row.episodeIndex : 1,
            ),
            progress: row.durationMs <= 0
                ? 0
                : (row.positionMs / row.durationMs).clamp(0.0, 1.0).toDouble(),
            tokens: tokens,
            onTap: () => unawaited(_openPlayer(row)),
          ),
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Account pane
  // ---------------------------------------------------------------------------

  Widget _accountPane(AppLocalizations l10n, RedfruitTokens tokens) {
    if (!_controller.signedIn) {
      return _SignInPrompt(
        message: l10n.librarySignInPrompt,
        ctaLabel: l10n.commonSignIn,
        tokens: tokens,
        onSignIn: () => context.push('/account'),
      );
    }

    final Widget body;
    if (_controller.cloudLoading &&
        _controller.cloudFavorites.isEmpty &&
        _controller.cloudHistory.isEmpty &&
        _controller.cloudReservations.isEmpty) {
      body = _Message(text: l10n.commonLoading, tokens: tokens);
    } else if (_controller.cloudFailed) {
      body = _ErrorCard(
        title: l10n.errorTitle,
        retryLabel: l10n.errorRetry,
        tokens: tokens,
        onRetry: () => unawaited(_controller.refresh()),
      );
    } else {
      switch (_controller.accountSection) {
        case LibraryAccountSection.favorites:
          body = _cloudFavorites(l10n, tokens);
        case LibraryAccountSection.cloudHistory:
          body = _cloudHistory(l10n, tokens);
        case LibraryAccountSection.reservations:
          body = _reservations(l10n, tokens);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _ChipStrip(
          children: <Widget>[
            _FilterChip(
              chipKey: const ValueKey<String>(
                'mobile-library-account-favorites',
              ),
              label: l10n.libraryFavorites,
              selected:
                  _controller.accountSection == LibraryAccountSection.favorites,
              tokens: tokens,
              onTap: () =>
                  _selectAccountSection(LibraryAccountSection.favorites),
            ),
            _FilterChip(
              chipKey: const ValueKey<String>('mobile-library-account-history'),
              label: l10n.libraryCloudHistory,
              selected:
                  _controller.accountSection ==
                  LibraryAccountSection.cloudHistory,
              tokens: tokens,
              onTap: () =>
                  _selectAccountSection(LibraryAccountSection.cloudHistory),
            ),
            _FilterChip(
              chipKey: const ValueKey<String>(
                'mobile-library-account-reservations',
              ),
              label: l10n.libraryReservations,
              selected:
                  _controller.accountSection ==
                  LibraryAccountSection.reservations,
              tokens: tokens,
              onTap: () =>
                  _selectAccountSection(LibraryAccountSection.reservations),
            ),
          ],
        ),
        if (_controller.accountSection ==
            LibraryAccountSection.reservations) ...[
          const SizedBox(height: 10),
          _ChipStrip(
            children: <Widget>[
              _FilterChip(
                chipKey: const ValueKey<String>(
                  'mobile-library-reservations-online',
                ),
                label: l10n.libraryOnline,
                selected: _controller.reservationsOnline,
                tokens: tokens,
                onTap: () => unawaited(_controller.setReservationsOnline(true)),
              ),
              _FilterChip(
                chipKey: const ValueKey<String>(
                  'mobile-library-reservations-upcoming',
                ),
                label: l10n.libraryUpcoming,
                selected: !_controller.reservationsOnline,
                tokens: tokens,
                onTap: () =>
                    unawaited(_controller.setReservationsOnline(false)),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Expanded(child: body),
      ],
    );
  }

  Widget _cloudFavorites(AppLocalizations l10n, RedfruitTokens tokens) {
    final rows = _controller.cloudFavorites;
    if (rows.isEmpty) {
      return _Message(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('mobile-library-empty'),
        tokens: tokens,
      );
    }
    return GridView.builder(
      key: const ValueKey<String>('mobile-library-cloud-favorites-grid'),
      padding: const EdgeInsets.only(bottom: 12),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 16,
        crossAxisSpacing: 12,
        childAspectRatio: 0.5,
      ),
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int index) {
        final SeriesCardDto card = rows[index];
        return MobilePosterCard(
          key: ValueKey<String>('mobile-library-cloud-favorite-${card.id}'),
          card: card,
          onTap: () => _openSeries(card.id),
        );
      },
    );
  }

  Widget _cloudHistory(AppLocalizations l10n, RedfruitTokens tokens) {
    final rows = _controller.cloudHistory;
    if (rows.isEmpty) {
      return _Message(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('mobile-library-empty'),
        tokens: tokens,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 12),
      itemCount: rows.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (BuildContext context, int index) {
        final CloudProgressDto row = rows[index];
        final double progress = row.progressRate > 0
            ? row.progressRate.clamp(0.0, 1.0).toDouble()
            : (row.totalMs <= 0
                  ? 0.0
                  : (row.currentPlayMs / row.totalMs)
                        .clamp(0.0, 1.0)
                        .toDouble());
        return _HistoryRow(
          rowKey: ValueKey<String>(
            'mobile-library-cloud-history-${row.seriesId}',
          ),
          title: row.title.isNotEmpty ? row.title : row.seriesId,
          coverUrl: row.coverUrl,
          episodeLabel: l10n.mobileEpisodeShort(row.vidIndex + 1),
          progress: progress,
          tokens: tokens,
          onTap: () => unawaited(_openCloudPlayer(row)),
        );
      },
    );
  }

  Widget _reservations(AppLocalizations l10n, RedfruitTokens tokens) {
    final rows = _controller.cloudReservations;
    if (rows.isEmpty) {
      return _Message(
        text: l10n.libraryEmpty,
        messageKey: const ValueKey<String>('mobile-library-empty'),
        tokens: tokens,
      );
    }
    return GridView.builder(
      key: const ValueKey<String>('mobile-library-reservations-grid'),
      padding: const EdgeInsets.only(bottom: 12),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 16,
        crossAxisSpacing: 12,
        childAspectRatio: 0.5,
      ),
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int index) {
        final SeriesCardDto card = rows[index];
        return MobilePosterCard(
          key: ValueKey<String>('mobile-library-reservation-${card.id}'),
          card: card,
          onTap: () => _openSeries(card.id),
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// Small building blocks
// -----------------------------------------------------------------------------

class _NavCircleButton extends StatelessWidget {
  const _NavCircleButton({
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
            onTap: () {
              AppHaptics.selection();
              onTap();
            },
            child: LiquidGlassSurface(
              variant: GlassVariant.regular,
              borderRadius: const BorderRadius.all(Radius.circular(22)),
              child: Icon(icon, size: 21, color: tokens.labelPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChipStrip extends StatelessWidget {
  const _ChipStrip({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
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

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.chipKey,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final Key chipKey;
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
      // The label already says what the chip is; without this the child Text
      // is announced a second time.
      excludeSemantics: true,
      child: GestureDetector(
        key: chipKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? tokens.accent : tokens.bgElevated,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: selected ? tokens.accentOnFill : tokens.labelSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _FavoriteTile extends StatelessWidget {
  const _FavoriteTile({
    required this.tileKey,
    required this.title,
    required this.coverUrl,
    required this.episodeCount,
    required this.tokens,
    required this.onTap,
    required this.onLongPress,
  });

  final Key tileKey;
  final String title;
  final String coverUrl;
  final int episodeCount;
  final RedfruitTokens tokens;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Semantics(
      container: true,
      button: true,
      label: title,
      child: GestureDetector(
        key: tileKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 2 / 3,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: ColoredBox(
                  color: tokens.bgElevated,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      HomeProxyImage(
                        rawUrl: coverUrl,
                        fit: BoxFit.cover,
                        cacheWidth: 360,
                      ),
                      if (episodeCount > 0)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xB3000000),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              l10n.detailTotalEpisodes(episodeCount),
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                height: 1.25,
                color: tokens.labelPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.rowKey,
    required this.title,
    required this.coverUrl,
    required this.episodeLabel,
    required this.progress,
    required this.tokens,
    required this.onTap,
  });

  final Key rowKey;
  final String title;
  final String coverUrl;
  final String episodeLabel;
  final double progress;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: tokens.bgElevated,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: rowKey,
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 72,
                height: 96,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: ColoredBox(
                    color: tokens.bgGrouped,
                    child: coverUrl.isEmpty
                        ? Icon(
                            Icons.play_circle_outline_rounded,
                            size: 26,
                            color: tokens.labelTertiary,
                          )
                        : HomeProxyImage(
                            rawUrl: coverUrl,
                            fit: BoxFit.cover,
                            cacheWidth: 216,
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
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      episodeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: tokens.labelSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3,
                        backgroundColor: tokens.separator,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          tokens.accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: tokens.labelTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DismissBackground extends StatelessWidget {
  const _DismissBackground({required this.tokens});

  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.only(right: 22),
      decoration: BoxDecoration(
        color: const Color(0xFFFF3B30).withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(
            Icons.delete_outline_rounded,
            size: 20,
            color: Colors.white,
          ),
          const SizedBox(width: 6),
          Text(
            l10n.mobileDelete,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _SignInPrompt extends StatelessWidget {
  const _SignInPrompt({
    required this.message,
    required this.ctaLabel,
    required this.tokens,
    required this.onSignIn,
  });

  final String message;
  final String ctaLabel;
  final RedfruitTokens tokens;
  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        key: const ValueKey<String>('mobile-library-signin-prompt'),
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: tokens.bgElevated,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.cloud_outlined, size: 30, color: tokens.labelSecondary),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                height: 1.4,
                color: tokens.labelSecondary,
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 44,
              child: Material(
                color: tokens.accent,
                borderRadius: BorderRadius.circular(22),
                child: InkWell(
                  key: const ValueKey<String>('mobile-library-signin-cta'),
                  borderRadius: BorderRadius.circular(22),
                  onTap: () {
                    AppHaptics.selection();
                    onSignIn();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 26),
                    child: Center(
                      child: Text(
                        ctaLabel,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: tokens.accentOnFill,
                        ),
                      ),
                    ),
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

class _Message extends StatelessWidget {
  const _Message({required this.text, required this.tokens, this.messageKey});

  final String text;
  final RedfruitTokens tokens;
  final Key? messageKey;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        text,
        key: messageKey,
        style: TextStyle(fontSize: 14, color: tokens.labelTertiary),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({
    required this.title,
    required this.retryLabel,
    required this.tokens,
    required this.onRetry,
  });

  final String title;
  final String retryLabel;
  final RedfruitTokens tokens;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: tokens.labelSecondary),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 44,
            width: 120,
            child: Material(
              color: tokens.bgElevated,
              borderRadius: BorderRadius.circular(22),
              child: InkWell(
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
}
