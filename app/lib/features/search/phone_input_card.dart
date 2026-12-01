// SPDX-License-Identifier: GPL-3.0-only
// LAN phone-input card: QR code + 1 s polling of the Rust phone bridge.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/bridge.dart';
import '../../core/lan_ip.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';

/// Lets the viewer type the query on a phone on the same Wi-Fi.
///
/// The card resolves the LAN IPv4 address, asks Rust to start the phone-input
/// server, shows its URL as a QR code and polls once a second. A missing
/// address, a dead server or one failed poll degrade quietly — search by remote
/// always keeps working.
class PhoneInputCard extends ConsumerStatefulWidget {
  const PhoneInputCard({super.key, required this.onQuery});

  /// A complete query typed on the phone.
  final ValueChanged<String> onQuery;

  @override
  ConsumerState<PhoneInputCard> createState() => _PhoneInputCardState();
}

class _PhoneInputCardState extends ConsumerState<PhoneInputCard> {
  static const Duration pollInterval = Duration(seconds: 1);

  late final Bridge _bridge;

  PhoneInputSessionDto? _session;
  Timer? _poll;
  bool _unavailable = false;

  @override
  void initState() {
    super.initState();
    // Captured eagerly: `dispose` must be able to stop the session even when
    // the LAN probe never finished.
    _bridge = ref.read(bridgeProvider);
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    String? ip;
    try {
      ip = await ref.read(lanIpv4Provider.future);
    } catch (_) {
      ip = null;
    }
    if (!mounted) return;
    if (ip == null || ip.isEmpty) {
      setState(() => _unavailable = true);
      return;
    }
    try {
      final PhoneInputSessionDto session = await _bridge.startPhoneInput(
        lanIpv4: ip,
      );
      if (!mounted) return;
      setState(() => _session = session);
      _poll = Timer.periodic(
        pollInterval,
        (_) => unawaited(_pollOnce(session.token)),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _unavailable = true);
    }
  }

  Future<void> _pollOnce(String token) async {
    try {
      final String? answer = await _bridge.pollPhoneInput(token: token);
      if (!mounted || answer == null) return;
      final String trimmed = answer.trim();
      if (trimmed.isEmpty) return;
      widget.onQuery(trimmed);
    } catch (_) {
      // One failed poll must never kill the loop; the next tick retries.
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _poll = null;
    unawaited(_stopSession());
    super.dispose();
  }

  Future<void> _stopSession() async {
    try {
      await _bridge.stopPhoneInput();
    } catch (_) {
      // Shutdown is best effort: the screen is already going away.
    }
  }

  @override
  Widget build(BuildContext context) {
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
        child: _content(l10n, tokens),
      ),
    );
  }

  Widget _content(AppLocalizations l10n, RedfruitTokens tokens) {
    final PhoneInputSessionDto? session = _session;
    if (session == null) {
      return Row(
        children: <Widget>[
          Icon(
            _unavailable ? Icons.wifi_off_rounded : Icons.smartphone_outlined,
            size: 22,
            color: tokens.labelTertiary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _unavailable ? l10n.searchPhoneUnavailable : l10n.commonLoading,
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
