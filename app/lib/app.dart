// SPDX-License-Identifier: GPL-3.0-only
// Root widget: themes, locale override and the router graph.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/bridge.dart';
import 'core/form_factor.dart';
import 'core/playback_target.dart';
import 'data/settings_store.dart';
import 'design/theme_tokens.dart';
import 'features/diagnostics/frame_stats_badge.dart';
import 'features/search/phone_search_receiver.dart';
import 'l10n/app_localizations.dart';
import 'router.dart';

class RedfruitApp extends ConsumerWidget {
  const RedfruitApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final router = ref.watch(routerProvider);
    final locale = settings.localeOverride;

    // The phone receiver is device-wide, not tied to the search route. A query
    // is answered on the phone itself; only a pick opens playback, from Home,
    // Detail, Player, anywhere.
    if (ref.watch(formFactorProvider) == AppFormFactor.tv) {
      ref.read(phoneSearchReceiverProvider.notifier).ensureStarted();
      ref.listen<PhoneSearchReceiverState>(
        phoneSearchReceiverProvider,
        (PhoneSearchReceiverState? previous, PhoneSearchReceiverState next) {
          if (next.pickSeq == previous?.pickSeq) return;
          final PhoneInputPickDto? pick = next.lastPick;
          if (pick == null) return;
          unawaited(openSeriesOnTv(ref: ref, router: router, pick: pick));
        },
      );
    }

    return MaterialApp.router(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      theme: RedfruitTokens.themeData(settings.themePreset),
      routerConfig: router,
      // Above the Navigator so the badge covers every route: the detail and
      // player routes are siblings of the shell route, not its children, so a
      // badge inside AppShell would miss exactly the screens that matter.
      builder: (BuildContext context, Widget? child) => Stack(
        children: <Widget>[
          child!,
          if (settings.showFpsCounter) const FrameStatsBadge(),
        ],
      ),
      locale: locale == null ? null : Locale(locale),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
    );
  }
}
