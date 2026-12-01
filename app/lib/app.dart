// SPDX-License-Identifier: GPL-3.0-only
// Root widget: themes, locale override and the router graph.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/settings_store.dart';
import 'design/theme_tokens.dart';
import 'l10n/app_localizations.dart';
import 'router.dart';

class RedfruitApp extends ConsumerWidget {
  const RedfruitApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final router = ref.watch(routerProvider);
    final locale = settings.localeOverride;

    return MaterialApp.router(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      theme: RedfruitTokens.themeData(settings.themePreset),
      routerConfig: router,
      locale: locale == null ? null : Locale(locale),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
    );
  }
}
