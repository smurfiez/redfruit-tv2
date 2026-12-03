// SPDX-License-Identifier: GPL-3.0-only
// Favourites for the phone reels: Drift is the source of truth, the cloud is a
// best-effort mirror, and `favoriteRevisionProvider` keeps every screen aligned.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/favorite_revision.dart';
import '../../core/session.dart';
import '../../data/database.dart';
import '../../di.dart';

/// The set of series ids that are favourited, readable from any phone screen.
///
/// Deliberately the same storage contract as `DetailController`: local Drift
/// rows win on read, and a signed-in toggle is mirrored with
/// `bridge.setCloudFavorite` so the two screens never diverge.
class MobileFavoritesNotifier extends StateNotifier<Set<String>> {
  MobileFavoritesNotifier({
    required this.bridge,
    required this.database,
    required this.session,
    this.onChanged,
  }) : super(const <String>{});

  final Bridge bridge;
  final AppDatabase database;
  final SessionController session;

  /// Bumped after a persisted change so other screens re-read their own copy.
  final VoidCallback? onChanged;

  /// Re-reads the local favourite rows (no network).
  Future<void> load() async {
    try {
      final rows = await database.favorites();
      if (!mounted) return;
      final ids = <String>{for (final row in rows) row.seriesId};
      if (_sameIds(ids, state)) return;
      state = ids;
    } catch (_) {
      // A broken local row must never block the reels.
    }
  }

  /// Adds or removes [card], persisting to Drift and mirroring when signed in.
  ///
  /// Optimistic like `DetailController.toggleFavorite`: the heart flips first
  /// and reverts if the write fails.
  Future<void> toggle(SeriesCardDto card) async {
    final wasFavorite = state.contains(card.id);
    final next = !wasFavorite;
    _setFavorite(card.id, next);
    final credentials = session.state.credentialsJson;
    try {
      if (credentials != null) {
        await bridge.setCloudFavorite(
          credentialsJson: credentials,
          seriesId: card.id,
          add: next,
        );
      }
      if (next) {
        await database.addFavorite(
          seriesId: card.id,
          title: card.title,
          coverUrl: card.coverUrl,
          badge: card.badge,
          episodeCount: card.episodeCount,
        );
      } else {
        await database.removeFavorite(card.id);
      }
      onChanged?.call();
    } catch (_) {
      if (!mounted) return;
      _setFavorite(card.id, wasFavorite);
    }
  }

  void _setFavorite(String seriesId, bool favorite) {
    if (!mounted) return;
    final next = <String>{...state};
    if (favorite) {
      next.add(seriesId);
    } else {
      next.remove(seriesId);
    }
    state = next;
  }

  static bool _sameIds(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
}

/// Shared phone favourite state; listening to `favoriteRevisionProvider` keeps
/// it aligned with a toggle made on the detail screen or in the player HUD.
final mobileFavoritesProvider =
    StateNotifierProvider<MobileFavoritesNotifier, Set<String>>((ref) {
      final notifier = MobileFavoritesNotifier(
        bridge: ref.watch(bridgeProvider),
        database: ref.watch(databaseProvider),
        session: ref.watch(sessionProvider.notifier),
        onChanged: () => ref.read(favoriteRevisionProvider.notifier).state++,
      );
      ref.listen<int>(
        favoriteRevisionProvider,
        (int? previous, int next) => unawaited(notifier.load()),
      );
      unawaited(notifier.load());
      return notifier;
    });
