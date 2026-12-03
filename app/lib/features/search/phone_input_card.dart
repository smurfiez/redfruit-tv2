// SPDX-License-Identifier: GPL-3.0-only
// LAN phone-input card: static QR for the app-wide search receiver.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../design/theme_tokens.dart';
import '../../l10n/app_localizations.dart';
import 'phone_search_receiver.dart';

/// Lets the viewer type the query on a phone on the same Wi-Fi.
///
/// The card only renders the session owned by [phoneSearchReceiverProvider].
/// The server is never stopped here: it is a device-wide receiver that must
/// outlive this widget, including navigation away from the search screen.
class PhoneInputCard extends ConsumerStatefulWidget {
  const PhoneInputCard({super.key, required this.onQuery});

  /// A complete query typed on the phone (used when mounted standalone).
  final ValueChanged<String> onQuery;

  @override
  ConsumerState<PhoneInputCard> createState() => _PhoneInputCardState();
}

class _PhoneInputCardState extends ConsumerState<PhoneInputCard> {
  @override
  void initState() {
    super.initState();
    ref.read(phoneSearchReceiverProvider.notifier).ensureStarted();
  }

  @override
  Widget build(BuildContext context) {
    final PhoneSearchReceiverState state = ref.watch(
      phoneSearchReceiverProvider,
    );

    // Under `RedfruitApp` the app-level listener already navigates with the
    // delivered query; only a standalone card drives `onQuery` directly.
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
        widget.onQuery(query);
      },
    );

    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.bgGrouped,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: tokens.separator),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: _content(state, l10n, tokens),
      ),
    );
  }

  Widget _content(
    PhoneSearchReceiverState state,
    AppLocalizations l10n,
    RedfruitTokens tokens,
  ) {
    final session = state.session;
    if (session == null) {
      return Row(
        children: <Widget>[
          Icon(
            state.unavailable ? Icons.wifi_off_rounded : Icons.smartphone_outlined,
            size: 22,
            color: tokens.labelTertiary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              state.unavailable ? l10n.searchPhoneUnavailable : l10n.commonLoading,
              maxLines: 2,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w400,
                color: tokens.labelSecondary,
              ),
            ),
          ),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: QrImageView(
              key: const ValueKey<String>('search-phone-qr'),
              data: session.url,
              size: 104,
              padding: EdgeInsets.zero,
              backgroundColor: Colors.white,
              eyeStyle: const QrEyeStyle(
                eyeShape: QrEyeShape.square,
                color: Color(0xFF1D1D1F),
              ),
              dataModuleStyle: const QrDataModuleStyle(
                dataModuleShape: QrDataModuleShape.square,
                color: Color(0xFF1D1D1F),
              ),
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                l10n.searchPhoneTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.searchPhoneHint,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w400,
                  color: tokens.labelSecondary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                session.url,
                key: const ValueKey<String>('search-phone-url'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: tokens.labelTertiary,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
