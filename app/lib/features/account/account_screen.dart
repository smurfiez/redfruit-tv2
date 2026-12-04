// SPDX-License-Identifier: GPL-3.0-only
// Account screen: QR sign-in split card and the signed-in profile panel.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/focus/remote_key_handler.dart';
import '../../core/session.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import 'account_controller.dart';

/// Sign-in (QR only) and sign-out for the Redfruit account.
class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  late final AccountController _controller = AccountController(
    ref.read(bridgeProvider),
    ref.read(sessionProvider.notifier),
  );

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    await ref.read(sessionProvider.notifier).restore();
    if (!mounted) return;
    await _controller.validateRestoredSession(
      ref.read(sessionProvider).credentialsJson,
    );
    if (!mounted) return;
    if (!ref.read(sessionProvider).signedIn &&
        _controller.phase == QrLoginPhase.idle) {
      await _controller.begin();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _confirmSignOut() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => _SignOutDialog(
        title: l10n.accountSignOut,
        body: l10n.accountLogoutConfirm,
        cancelLabel: l10n.commonCancel,
        confirmLabel: l10n.commonConfirm,
      ),
    );
    if (confirmed != true) return;
    await ref.read(sessionProvider.notifier).signOut();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final session = ref.watch(sessionProvider);

    // Keep the QR flow in sync with the session: signed in stops polling,
    // signing out starts a fresh code.
    ref.listen<SessionState>(sessionProvider, (
      SessionState? previous,
      SessionState next,
    ) {
      if (next.signedIn) {
        _controller.stop();
      } else if (previous?.signedIn ?? false) {
        unawaited(_controller.begin());
      }
    });

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 20, 32, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.accountSignInTitle,
                style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
              const SizedBox(height: 18),
              Expanded(
                child: ListenableBuilder(
                  listenable: _controller,
                  builder: (BuildContext context, Widget? child) =>
                      session.signedIn
                      ? _SignedInPanel(
                          displayName: session.displayName,
                          avatarUrl: session.avatarUrl,
                          signOutLabel: l10n.accountSignOut,
                          fallbackLabel: l10n.navAccount,
                          cloudAccountNotProvisioned:
                              _controller.cloudAccountNotProvisioned,
                          onSignOut: _confirmSignOut,
                        )
                      : _SignedOutPanel(
                          controller: _controller,
                          onRefresh: _controller.begin,
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Signed out — QR on the left, live status on the right
// ---------------------------------------------------------------------------

class _SignedOutPanel extends StatelessWidget {
  const _SignedOutPanel({required this.controller, required this.onRefresh});

  final AccountController controller;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(flex: 5, child: _QrCard(controller: controller)),
        const SizedBox(width: 26),
        Expanded(
          flex: 4,
          child: _StatusCard(controller: controller, onRefresh: onRefresh),
        ),
      ],
    );
  }
}

class _QrCard extends StatelessWidget {
  const _QrCard({required this.controller});

  final AccountController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final qr = controller.qr;
    final dimmed = controller.phase == QrLoginPhase.expired;

    return LiquidGlassSurface(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // White quiet-zone pad: high contrast scans on a TV panel.
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: SizedBox(
                    width: 280,
                    height: 280,
                    child: qr == null
                        ? Center(
                            child: Text(
                              l10n.commonLoading,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w400,
                                color: Colors.black54,
                              ),
                            ),
                          )
                        : Opacity(
                            opacity: dimmed ? 0.28 : 1,
                            child: QrImageView(
                              key: const ValueKey<String>('account-qr'),
                              data: qr.qrUrl,
                              size: 280,
                              padding: EdgeInsets.zero,
                              backgroundColor: Colors.white,
                              errorCorrectionLevel: QrErrorCorrectLevel.M,
                            ),
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                l10n.accountScanInstructions,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                  color: tokens.labelPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.controller, required this.onRefresh});

  final AccountController controller;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final phase = controller.phase;

    final IconData icon;
    final Color iconColor;
    final String status;
    switch (phase) {
      case QrLoginPhase.idle:
      case QrLoginPhase.loading:
        icon = Icons.qr_code_2_rounded;
        iconColor = tokens.labelSecondary;
        status = l10n.commonLoading;
      case QrLoginPhase.waitingScan:
        icon = Icons.qr_code_2_rounded;
        iconColor = tokens.accent;
        status = l10n.accountWaitingScan;
      case QrLoginPhase.scanned:
        icon = Icons.phonelink_ring_rounded;
        iconColor = tokens.accent;
        status = l10n.accountScanned;
      case QrLoginPhase.expired:
        icon = Icons.timer_off_outlined;
        iconColor = tokens.labelSecondary;
        status = l10n.accountExpired;
      case QrLoginPhase.failed:
        icon = Icons.error_outline_rounded;
        iconColor = tokens.accent;
        status = l10n.errorTitle;
      case QrLoginPhase.authorized:
        icon = Icons.check_circle_outline_rounded;
        iconColor = tokens.accent;
        status = l10n.commonLoading;
    }

    final showRefresh =
        phase == QrLoginPhase.expired || phase == QrLoginPhase.failed;

    return LiquidGlassSurface(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 64, color: iconColor),
              const SizedBox(height: 22),
              Text(
                status,
                key: const ValueKey<String>('account-status'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                l10n.accountScanInstructions,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w400,
                  color: tokens.labelSecondary,
                ),
              ),
              if (showRefresh) ...<Widget>[
                const SizedBox(height: 26),
                _AccountAction(
                  key: phase == QrLoginPhase.expired
                      ? const ValueKey<String>('account-refresh-qr')
                      : const ValueKey<String>('account-retry-qr'),
                  label: phase == QrLoginPhase.expired
                      ? l10n.accountRefreshQr
                      : l10n.errorRetry,
                  icon: Icons.refresh_rounded,
                  autofocus: true,
                  onPressed: () => unawaited(onRefresh()),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Signed in
// ---------------------------------------------------------------------------

class _SignedInPanel extends ConsumerWidget {
  const _SignedInPanel({
    required this.displayName,
    required this.avatarUrl,
    required this.signOutLabel,
    required this.fallbackLabel,
    required this.cloudAccountNotProvisioned,
    required this.onSignOut,
  });

  final String? displayName;
  final String? avatarUrl;
  final String signOutLabel;
  final String fallbackLabel;
  final bool cloudAccountNotProvisioned;
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = RedfruitTokens.of(context);
    return LiquidGlassSurface(
      padding: const EdgeInsets.all(32),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _Avatar(rawUrl: avatarUrl),
              const SizedBox(height: 22),
              Text(
                displayName ?? fallbackLabel,
                key: const ValueKey<String>('account-nickname'),
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
              if (cloudAccountNotProvisioned) ...<Widget>[
                const SizedBox(height: 16),
                Text(
                  AppLocalizations.of(context).accountCloudNotProvisioned,
                  key: const ValueKey<String>('account-cloud-not-provisioned'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, color: tokens.labelSecondary),
                ),
              ],
              const SizedBox(height: 30),
              _AccountAction(
                key: const ValueKey<String>('account-sign-out'),
                label: signOutLabel,
                icon: Icons.logout_rounded,
                autofocus: true,
                onPressed: () => unawaited(onSignOut()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Avatar extends ConsumerWidget {
  const _Avatar({required this.rawUrl});

  final String? rawUrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = RedfruitTokens.of(context);
    final url = rawUrl;
    final placeholder = Icon(
      Icons.person_rounded,
      size: 64,
      color: tokens.labelSecondary,
    );
    return ClipOval(
      child: SizedBox(
        width: 132,
        height: 132,
        child: url == null || url.isEmpty
            ? ColoredBox(color: tokens.bgGrouped, child: placeholder)
            : FutureBuilder<String>(
                future: ref
                    .read(bridgeProvider)
                    .imageProxyUrl(rawHttpsUrl: url),
                builder: (BuildContext context, AsyncSnapshot<String> snap) {
                  final proxied = snap.data;
                  if (proxied == null || proxied.isEmpty) {
                    return ColoredBox(
                      color: tokens.bgGrouped,
                      child: placeholder,
                    );
                  }
                  return Image.network(
                    proxied,
                    fit: BoxFit.cover,
                    cacheWidth: 264,
                    errorBuilder: (_, _, _) =>
                        ColoredBox(color: tokens.bgGrouped, child: placeholder),
                  );
                },
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared pieces
// ---------------------------------------------------------------------------

/// Focusable, rim-lit action used by every button on this screen.
class _AccountAction extends StatefulWidget {
  const _AccountAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.autofocus = false,
    this.dense = false,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final bool autofocus;
  final bool dense;

  @override
  State<_AccountAction> createState() => _AccountActionState();
}

class _AccountActionState extends State<_AccountAction> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onPressed();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 150),
          padding: EdgeInsets.symmetric(
            horizontal: widget.dense ? 18 : 26,
            vertical: widget.dense ? 10 : 14,
          ),
          decoration: BoxDecoration(
            color: widget.dense ? Colors.transparent : tokens.accent,
            borderRadius: BorderRadius.circular(30),
            border: Border.all(
              color: _focused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (widget.icon != null) ...<Widget>[
                Icon(
                  widget.icon,
                  size: widget.dense ? 18 : 20,
                  color: widget.dense
                      ? tokens.labelPrimary
                      : tokens.accentOnFill,
                ),
                const SizedBox(width: 8),
              ],
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: widget.dense ? 15 : 17,
                  fontWeight: FontWeight.w600,
                  color: widget.dense
                      ? tokens.labelPrimary
                      : tokens.accentOnFill,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SignOutDialog extends StatelessWidget {
  const _SignOutDialog({
    required this.title,
    required this.body,
    required this.cancelLabel,
    required this.confirmLabel,
  });

  final String title;
  final String body;
  final String cancelLabel;
  final String confirmLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return AlertDialog(
      backgroundColor: tokens.bgElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w600,
          color: tokens.labelPrimary,
        ),
      ),
      content: Text(
        body,
        key: const ValueKey<String>('account-logout-confirm'),
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w400,
          color: tokens.labelSecondary,
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
      actions: <Widget>[
        _AccountAction(
          key: const ValueKey<String>('account-sign-out-cancel'),
          label: cancelLabel,
          dense: true,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        _AccountAction(
          key: const ValueKey<String>('account-sign-out-confirm'),
          label: confirmLabel,
          dense: true,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }
}
