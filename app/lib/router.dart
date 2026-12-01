// SPDX-License-Identifier: GPL-3.0-only
// GoRouter graph: five shell tabs + Account/Settings, detail and player.

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'features/account/account_screen.dart';
import 'features/app_shell.dart';
import 'features/detail/detail_screen.dart';
import 'features/discover/discover_screen.dart';
import 'features/home/home_screen.dart';
import 'features/library/library_screen.dart';
import 'features/player/player_screen.dart';
import 'features/ranking/ranking_screen.dart';
import 'features/search/search_screen.dart';
import 'features/settings/settings_screen.dart';

/// One primary tab inside the pill navigation.
GoRoute _tab(String path, Widget Function() build) {
  return GoRoute(path: path, builder: (context, state) => build());
}

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    initialLocation: '/home',
    routes: <RouteBase>[
      ShellRoute(
        builder: (context, state, child) =>
            AppShell(currentPath: state.uri.path, child: child),
        routes: <RouteBase>[
          _tab('/home', () => const HomeScreen()),
          _tab('/discover', () => const DiscoverScreen()),
          _tab('/rankings', () => const RankingScreen()),
          _tab('/search', () => const SearchScreen()),
          _tab('/library', () => const LibraryScreen()),
          _tab('/account', () => const AccountScreen()),
          _tab('/settings', () => const SettingsScreen()),
        ],
      ),
      GoRoute(
        path: '/detail/:seriesId',
        builder: (context, state) => DetailScreen(
          seriesId: state.pathParameters['seriesId'] ?? '',
        ),
      ),
      GoRoute(
        path: '/player/:seriesId/:episodeId',
        builder: (context, state) {
          final startMs = int.tryParse(
            state.uri.queryParameters['startMs'] ?? '',
          );
          return PlayerScreen(
            seriesId: state.pathParameters['seriesId'] ?? '',
            episodeId: state.pathParameters['episodeId'] ?? '',
            startAt: startMs == null ? null : Duration(milliseconds: startMs),
          );
        },
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
