// SPDX-License-Identifier: GPL-3.0-only
// GoRouter graph: the TV tree (five shell tabs + Account/Settings, detail and
// player) and the phone tree (IndexedStack branches + pushed cover routes).

import 'package:flutter/cupertino.dart' show CupertinoPage;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/form_factor.dart';
import 'features/account/account_screen.dart';
import 'features/app_shell.dart';
import 'features/detail/detail_screen.dart';
import 'features/discover/discover_screen.dart';
import 'features/home/home_screen.dart';
import 'features/library/library_screen.dart';
import 'features/mobile/account/mobile_account_screen.dart';
import 'features/mobile/detail/mobile_detail_screen.dart';
import 'features/mobile/discover/mobile_discover_screen.dart';
import 'features/mobile/home/mobile_home_screen.dart';
import 'features/mobile/library/mobile_library_screen.dart';
import 'features/mobile/mobile_app_shell.dart';
import 'features/mobile/player/mobile_player_screen.dart';
import 'features/mobile/ranking/mobile_ranking_screen.dart';
import 'features/mobile/search/mobile_search_screen.dart';
import 'features/mobile/settings/mobile_settings_screen.dart';
import 'features/player/player_screen.dart';
import 'features/ranking/ranking_screen.dart';
import 'features/search/search_screen.dart';
import 'features/settings/settings_screen.dart';

/// One primary tab inside the pill navigation.
GoRoute _tab(String path, Widget Function(GoRouterState state) build) {
  return GoRoute(path: path, builder: (context, state) => build(state));
}

/// One phone tab inside the IndexedStack shell.
GoRoute _mobileTab(String path, Widget Function() build) {
  return GoRoute(path: path, builder: (context, state) => build());
}

final routerProvider = Provider<GoRouter>((ref) {
  final formFactor = ref.watch(formFactorProvider);
  final router = formFactor == AppFormFactor.mobile
      ? _mobileRouter()
      : _tvRouter();
  ref.onDispose(router.dispose);
  return router;
});

/// The 10-foot graph. Behavior must stay byte-for-byte identical to the
/// pre-form-factor router: same initial location, same shell, same tabs.
GoRouter _tvRouter() {
  return GoRouter(
    initialLocation: '/home',
    routes: <RouteBase>[
      ShellRoute(
        builder: (context, state, child) =>
            AppShell(currentPath: state.uri.path, child: child),
        routes: <RouteBase>[
          _tab('/home', (state) => const HomeScreen()),
          _tab(
            '/discover',
            (state) => DiscoverScreen(
              initialTag: state.uri.queryParameters['tag'],
            ),
          ),
          _tab('/rankings', (state) => const RankingScreen()),
          GoRoute(
            path: '/search',
            builder: (context, state) => SearchScreen(
              initialQuery: state.uri.queryParameters['q'],
              searchSeq: state.uri.queryParameters['seq'],
            ),
          ),
          _tab('/library', (state) => const LibraryScreen()),
          _tab('/account', (state) => const AccountScreen()),
          _tab('/settings', (state) => const SettingsScreen()),
        ],
      ),
      GoRoute(
        path: '/detail/:seriesId',
        builder: (context, state) =>
            DetailScreen(seriesId: state.pathParameters['seriesId'] ?? ''),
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
}

/// The phone graph: five state-preserving branches under [MobileAppShell] and
/// cover routes that hide the tab bar with native Cupertino transitions.
GoRouter _mobileRouter() {
  return GoRouter(
    initialLocation: '/home',
    routes: <RouteBase>[
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            MobileAppShell(navigationShell: navigationShell),
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              _mobileTab('/home', () => const MobileHomeScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              _mobileTab('/discover', () => const MobileDiscoverScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              _mobileTab('/rankings', () => const MobileRankingScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              _mobileTab('/library', () => const MobileLibraryScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              _mobileTab('/search', () => const MobileSearchScreen()),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/detail/:seriesId',
        pageBuilder: (context, state) => CupertinoPage<void>(
          key: state.pageKey,
          child: MobileDetailScreen(
            seriesId: state.pathParameters['seriesId'] ?? '',
          ),
        ),
      ),
      GoRoute(
        path: '/account',
        pageBuilder: (context, state) => CupertinoPage<void>(
          key: state.pageKey,
          child: const MobileAccountScreen(),
        ),
      ),
      GoRoute(
        path: '/settings',
        pageBuilder: (context, state) => CupertinoPage<void>(
          key: state.pageKey,
          child: const MobileSettingsScreen(),
        ),
      ),
      GoRoute(
        path: '/player/:seriesId/:episodeId',
        pageBuilder: (context, state) {
          final startMs = int.tryParse(
            state.uri.queryParameters['startMs'] ?? '',
          );
          return CustomTransitionPage<void>(
            key: state.pageKey,
            fullscreenDialog: true,
            transitionDuration: const Duration(milliseconds: 220),
            reverseTransitionDuration: const Duration(milliseconds: 180),
            transitionsBuilder:
                (context, animation, secondaryAnimation, child) =>
                    MediaQuery.maybeDisableAnimationsOf(context) ?? false
                    ? child
                    : FadeTransition(opacity: animation, child: child),
            child: MobilePlayerScreen(
              seriesId: state.pathParameters['seriesId'] ?? '',
              episodeId: state.pathParameters['episodeId'] ?? '',
              startAt: startMs == null ? null : Duration(milliseconds: startMs),
            ),
          );
        },
      ),
    ],
  );
}
