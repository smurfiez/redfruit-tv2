// SPDX-License-Identifier: GPL-3.0-only
// GoRouter graph: five shell tabs + Account/Settings, detail and player.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'features/app_shell.dart';
import 'features/route_placeholder.dart';
import 'l10n/app_localizations.dart';

/// One primary tab inside the pill navigation.
GoRoute _tab(String path, String Function(AppLocalizations) title) {
  return GoRoute(
    path: path,
    builder: (context, state) => RoutePlaceholder(
      title: title(AppLocalizations.of(context)),
      body: path,
    ),
  );
}

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    initialLocation: '/home',
    routes: <RouteBase>[
      ShellRoute(
        builder: (context, state, child) => AppShell(
          currentPath: state.uri.path,
          child: child,
        ),
        routes: <RouteBase>[
          _tab('/home', (l10n) => l10n.navHome),
          _tab('/discover', (l10n) => l10n.navDiscover),
          _tab('/rankings', (l10n) => l10n.navRankings),
          _tab('/search', (l10n) => l10n.navSearch),
          _tab('/library', (l10n) => l10n.navLibrary),
          _tab('/account', (l10n) => l10n.navAccount),
          _tab('/settings', (l10n) => l10n.navSettings),
        ],
      ),
      GoRoute(
        path: '/detail/:seriesId',
        builder: (context, state) => RoutePlaceholder(
          fullscreen: true,
          title: state.pathParameters['seriesId'] ?? '',
          body: '/detail',
        ),
      ),
      GoRoute(
        path: '/player/:seriesId/:episodeId',
        builder: (context, state) => RoutePlaceholder(
          fullscreen: true,
          title:
              '${state.pathParameters['seriesId']} / ${state.pathParameters['episodeId']}',
          body: '/player',
        ),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
