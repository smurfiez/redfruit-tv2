// SPDX-License-Identifier: GPL-3.0-only
// Root widget: themes, locale override and the router graph.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/form_factor.dart';
import 'data/settings_store.dart';
import 'design/theme_tokens.dart';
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

    // The phone receiver is device-wide, not tied to the search route. Any
    // submitted query jumps to search from Home, Detail, Player, anywhere.
    if (ref.watch(formFactorProvider) == AppFormFactor.tv) {
      ref.read(phoneSearchReceiverProvider.notifier).ensureStarted();
      ref.listen<PhoneSearchReceiverState>(
        phoneSearchReceiverProvider,
        (PhoneSearchReceiverState? previous, PhoneSearchReceiverState next) {
          if (next.seq == previous?.seq) return;
          final String? query = next.lastQuery;
          if (query == null || query.trim().isEmpty) return;
          if (!ref
              .read(phoneSearchReceiverProvider.notifier)
              .claimDelivery(next.seq)) {
            return;
          }
          router.go(
            Uri(
              path: '/search',
              queryParameters: <String, String>{
                'q': query,
                'seq': '${next.seq}',
              },
            ).toString(),
          );
        },
      );
    }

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
