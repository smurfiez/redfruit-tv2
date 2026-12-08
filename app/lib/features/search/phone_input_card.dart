// SPDX-License-Identifier: GPL-3.0-only
// LAN phone-input card: static QR for the app-wide search receiver.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../design/theme_tokens.dart';
import '../../l10n/app_localizations.dart';
import 'phone_search_receiver.dart';

/// Shows the QR for the app-wide phone page on the same Wi-Fi.
///
/// The card only renders the session owned by [phoneSearchReceiverProvider].
/// The server is never stopped here: it is a device-wide receiver that must
/// outlive this widget, including navigation away from the search screen.
///
/// The on-screen A–Z pad is Latin-only, so this card is the only way to enter a
/// Chinese query. It is a focus target (SELECT enlarges the code) so the D-pad
/// can reach it, but it never requests focus on its own: the search field keeps
/// initial focus.
class PhoneInputCard extends ConsumerStatefulWidget {
  const PhoneInputCard({super.key});

  @override
  ConsumerState<PhoneInputCard> createState() => _PhoneInputCardState();
}

class _PhoneInputCardState extends ConsumerState<PhoneInputCard> {
  final FocusNode _node = FocusNode(debugLabel: 'search-phone-card');
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    ref.read(phoneSearchReceiverProvider.notifier).ensureStarted();
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) != RemoteAction.activate) {
      return KeyEventResult.ignored;
    }
    final String? url = ref.read(phoneSearchReceiverProvider).session?.url;
    if (url == null) return KeyEventResult.ignored;
    unawaited(_showLargeQr(url));
    return KeyEventResult.handled;
  }

  /// The inline code is only ~100 dp wide, which is a stretch to scan from a
  /// sofa; SELECT opens the same URL at couch-readable size.
  Future<void> _showLargeQr(String url) async {
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => _PhoneQrDialog(url: url),
    );
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final PhoneSearchReceiverState state = ref.watch(
      phoneSearchReceiverProvider,
    );
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final PhoneInputSessionDto? session = state.session;

    return Focus(
      focusNode: _node,
      canRequestFocus: session != null,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: session == null
            ? null
            : () {
                _node.requestFocus();
                unawaited(_showLargeQr(session.url));
              },
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.bgGrouped,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: _focused ? 2 : 1,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: _content(state, l10n, tokens),
          ),
        ),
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
                fontSize: RedfruitTokens.tvBodySmall,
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
                  fontSize: RedfruitTokens.tvBodyMedium,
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
                  fontSize: RedfruitTokens.tvBodySmall,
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

/// The same phone URL at a size that scans from the couch.
class _PhoneQrDialog extends StatelessWidget {
  const _PhoneQrDialog({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    return Focus(
      // BACK closes the dialog instead of letting the shell pop the screen.
      // `canPop` guards a double delivery (BACK reaching both the inner close
      // button and this fallback in one frame) from popping the search screen.
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is KeyDownEvent &&
            remoteActionFor(event.logicalKey) == RemoteAction.back) {
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Dialog(
        key: const ValueKey<String>('search-phone-qr-dialog'),
        backgroundColor: tokens.bgElevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.searchPhoneTitle,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
              const SizedBox(height: 12),
              Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: QrImageView(
                      key: const ValueKey<String>('search-phone-qr-large'),
                      data: url,
                      size: 240,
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
              ),
              const SizedBox(height: 12),
              Text(
                l10n.searchPhoneHint,
                style: TextStyle(
                  fontSize: RedfruitTokens.tvBodySmall,
                  fontWeight: FontWeight.w400,
                  color: tokens.labelSecondary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                url,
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
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: _CloseButton(label: l10n.commonClose),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Minimal focusable close pill; the search screen's pill is private to it.
class _CloseButton extends StatefulWidget {
  const _CloseButton({required this.label});

  final String label;

  @override
  State<_CloseButton> createState() => _CloseButtonState();
}

class _CloseButtonState extends State<_CloseButton> {
  bool _focused = false;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final RemoteAction? action = remoteActionFor(event.logicalKey);
    if (action == RemoteAction.activate || action == RemoteAction.back) {
      // BACK and SELECT can arrive together; the second pop must not fall
      // through to the search screen.
      if (Navigator.of(context).canPop()) Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final bool disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: () {
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
        },
        child: AnimatedContainer(
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 140),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: tokens.accent,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: _focused ? 2 : 1,
            ),
          ),
          child: Text(
            widget.label,
            maxLines: 1,
            style: TextStyle(
              fontSize: RedfruitTokens.tvLabelMedium,
              fontWeight: FontWeight.w500,
              color: tokens.accentOnFill,
            ),
          ),
        ),
      ),
    );
  }
}
