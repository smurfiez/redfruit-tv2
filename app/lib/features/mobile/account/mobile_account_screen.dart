// SPDX-License-Identifier: GPL-3.0-only
// Phone Account: QR sign-in with the Hongguo app, the iOS-only "open app /
// save QR / copy link" affordances and the grouped profile card with a
// destructive sign-out confirmation.

import 'dart:async';

import 'package:flutter/cupertino.dart'
    show
        CupertinoActionSheet,
        CupertinoActionSheetAction,
        showCupertinoModalPopup;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/bridge.dart';
import '../../../core/haptics.dart';
import '../../../core/session.dart';
import '../../../design/liquid_glass.dart';
import '../../../design/theme_tokens.dart';
import '../../../di.dart';
import '../../../l10n/app_localizations.dart';
import '../../account/account_controller.dart';
import '../../home/home_hero_card.dart';
import 'mobile_ios_utils.dart';

/// The pushed account page.
class MobileAccountScreen extends ConsumerStatefulWidget {
  const MobileAccountScreen({super.key});

  @override
  ConsumerState<MobileAccountScreen> createState() =>
      _MobileAccountScreenState();
}

class _MobileAccountScreenState extends ConsumerState<MobileAccountScreen> {
  late final AccountController _controller = AccountController(
    ref.read(bridgeProvider),
    ref.read(sessionProvider.notifier),
  );
  final MobileIosUtils _utils = const MobileIosUtils();

  AccountProfileDto? _profile;
  bool _savingQr = false;
  String? _toast;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    await ref.read(sessionProvider.notifier).restore();
    if (!mounted) return;
    if (ref.read(sessionProvider).signedIn) {
      unawaited(_loadProfile());
    } else {
      await _controller.begin();
    }
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    final credentials = ref.read(sessionProvider).credentialsJson;
    if (credentials == null) return;
    try {
      final profile = await ref
          .read(bridgeProvider)
          .accountProfile(credentialsJson: credentials);
      if (!mounted) return;
      setState(() => _profile = profile);
    } catch (_) {
      // The profile card falls back to the cached session name.
    }
  }

  // ---------------------------------------------------------------------------
  // Feedback
  // ---------------------------------------------------------------------------

  void _showToast(String message) {
    _toastTimer?.cancel();
    setState(() => _toast = message);
    _toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  void _back() {
    Navigator.of(context).maybePop();
  }

  Future<void> _confirmSignOut() async {
    final l10n = AppLocalizations.of(context);
    final bool? confirmed = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (BuildContext sheetContext) => CupertinoActionSheet(
        title: Text(l10n.accountSignOut),
        message: Text(l10n.mobileAccountLogoutConfirm),
        actions: <Widget>[
          CupertinoActionSheetAction(
            key: const ValueKey<String>('mobile-account-signout-confirm'),
            isDestructiveAction: true,
            onPressed: () => Navigator.of(sheetContext).pop(true),
            child: Text(l10n.accountSignOut),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          key: const ValueKey<String>('mobile-account-signout-cancel'),
          onPressed: () => Navigator.of(sheetContext).pop(false),
          child: Text(l10n.commonCancel),
        ),
      ),
    );
    if (confirmed != true) return;
    AppHaptics.heavy();
    await ref.read(sessionProvider.notifier).signOut();
    if (!mounted) return;
    setState(() => _profile = null);
  }

  Future<void> _openAuthApp(QrSessionDto qr) async {
    final ok = await _utils.openUrl(qr.appAuthUrl);
    if (!mounted || ok) return;
    _showToast(AppLocalizations.of(context).errorTitle);
  }

  Future<void> _copyAuthLink(QrSessionDto qr) async {
    await Clipboard.setData(ClipboardData(text: qr.appAuthUrl));
    if (!mounted) return;
    AppHaptics.light();
    _showToast(AppLocalizations.of(context).mobileLinkCopied);
  }

  Future<void> _saveQr(QrSessionDto qr) async {
    if (_savingQr) return;
    setState(() => _savingQr = true);
    final l10n = AppLocalizations.of(context);
    try {
      final painter = QrPainter(
        data: qr.qrUrl,
        version: QrVersions.auto,
        gapless: true,
        eyeStyle: const QrEyeStyle(
          eyeShape: QrEyeShape.square,
          color: Color(0xFF000000),
        ),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Color(0xFF000000),
        ),
      );
      final data = await painter.toImageData(600);
      if (data == null) throw StateError('empty QR image');
      final saved = await _utils.saveImageToPhotos(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      if (!mounted) return;
      _showToast(saved ? l10n.mobileQrSaved : l10n.errorTitle);
    } catch (_) {
      if (!mounted) return;
      _showToast(l10n.errorTitle);
    } finally {
      if (mounted) setState(() => _savingQr = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final session = ref.watch(sessionProvider);

    ref.listen<SessionState>(sessionProvider, (
      SessionState? previous,
      SessionState next,
    ) {
      if (next.signedIn) {
        _controller.stop();
        unawaited(_loadProfile());
      } else if (previous?.signedIn ?? false) {
        unawaited(_controller.begin());
      }
    });

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        child: Stack(
          children: <Widget>[
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                  child: Row(
                    children: <Widget>[
                      _GlassCircleButton(
                        buttonKey: const ValueKey<String>(
                          'mobile-account-back',
                        ),
                        icon: Icons.arrow_back_ios_new_rounded,
                        label: l10n.commonClose,
                        tokens: tokens,
                        onTap: _back,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          l10n.navAccount,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: tokens.labelPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: session.signedIn
                      ? _signedIn(context, session, tokens, l10n)
                      : ListenableBuilder(
                          listenable: _controller,
                          builder: (BuildContext context, Widget? child) =>
                              _signedOut(tokens, l10n),
                        ),
                ),
              ],
            ),
            if (_toast != null)
              Positioned(
                left: 24,
                right: 24,
                bottom: 28,
                child: IgnorePointer(
                  child: Container(
                    key: const ValueKey<String>('mobile-account-toast'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.labelPrimary.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      _toast!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: tokens.bgBase,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Signed in
  // ---------------------------------------------------------------------------

  Widget _signedIn(
    BuildContext context,
    SessionState session,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    final displayName =
        session.displayName ?? _profile?.name ?? l10n.navAccount;
    final avatarUrl = session.avatarUrl ?? _profile?.avatarUrl ?? '';
    final userId = _profile?.userId ?? '';

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
      children: <Widget>[
        Container(
          key: const ValueKey<String>('mobile-account-profile'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.bgElevated,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: <Widget>[
              ClipOval(
                child: SizedBox(
                  width: 58,
                  height: 58,
                  child: ColoredBox(
                    color: tokens.bgGrouped,
                    child: avatarUrl.isEmpty
                        ? Icon(
                            Icons.person_rounded,
                            size: 30,
                            color: tokens.labelTertiary,
                          )
                        : HomeProxyImage(
                            rawUrl: avatarUrl,
                            fit: BoxFit.cover,
                            cacheWidth: 174,
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
                      ),
                    ),
                    if (userId.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 3),
                      Text(
                        userId,
                        key: const ValueKey<String>('mobile-account-user-id'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: tokens.labelTertiary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        SizedBox(
          height: 48,
          child: Material(
            color: const Color(0xFF2A1418),
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              key: const ValueKey<String>('mobile-account-signout'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => unawaited(_confirmSignOut()),
              child: Center(
                child: Text(
                  l10n.accountSignOut,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFFF453A),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Signed out
  // ---------------------------------------------------------------------------

  Widget _signedOut(RedfruitTokens tokens, AppLocalizations l10n) {
    final qr = _controller.qr;
    final phase = _controller.phase;
    final waiting =
        phase == QrLoginPhase.expired || phase == QrLoginPhase.failed;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: <Widget>[
        Center(
          child: Container(
            key: const ValueKey<String>('mobile-account-qr-card'),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
            ),
            child: qr == null
                ? const SizedBox(
                    width: 200,
                    height: 200,
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    ),
                  )
                : QrImageView(
                    key: const ValueKey<String>('mobile-account-qr'),
                    data: qr.qrUrl,
                    size: 200,
                    backgroundColor: Colors.white,
                  ),
          ),
        ),
        const SizedBox(height: 14),
        Center(
          child: Container(
            key: const ValueKey<String>('mobile-account-status'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: tokens.bgElevated,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: _statusColor(phase, tokens),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    _statusLabel(phase, l10n),
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.labelSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: Text(
            l10n.accountScanInstructions,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: tokens.labelTertiary),
          ),
        ),
        const SizedBox(height: 20),
        if (qr != null && qr.appAuthUrl.isNotEmpty)
          _PrimaryButton(
            buttonKey: const ValueKey<String>('mobile-account-open-app'),
            label: l10n.mobileOpenAuthApp,
            icon: Icons.open_in_new_rounded,
            tokens: tokens,
            onTap: () => unawaited(_openAuthApp(qr)),
          ),
        if (qr != null) ...<Widget>[
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: _SecondaryButton(
                  buttonKey: const ValueKey<String>('mobile-account-save-qr'),
                  label: l10n.mobileSaveQr,
                  icon: Icons.download_rounded,
                  busy: _savingQr,
                  tokens: tokens,
                  onTap: () => unawaited(_saveQr(qr)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _SecondaryButton(
                  buttonKey: const ValueKey<String>('mobile-account-copy-link'),
                  label: l10n.mobileCopyAuthLink,
                  icon: Icons.link_rounded,
                  tokens: tokens,
                  onTap: () => unawaited(_copyAuthLink(qr)),
                ),
              ),
            ],
          ),
        ],
        if (waiting) ...<Widget>[
          const SizedBox(height: 14),
          SizedBox(
            height: 44,
            child: Material(
              color: tokens.bgElevated,
              borderRadius: BorderRadius.circular(22),
              child: InkWell(
                key: const ValueKey<String>('mobile-account-refresh'),
                borderRadius: BorderRadius.circular(22),
                onTap: () {
                  AppHaptics.selection();
                  unawaited(_controller.begin());
                },
                child: Center(
                  child: Text(
                    phase == QrLoginPhase.expired
                        ? l10n.accountRefreshQr
                        : l10n.errorRetry,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: tokens.labelPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _statusLabel(QrLoginPhase phase, AppLocalizations l10n) {
    switch (phase) {
      case QrLoginPhase.idle:
      case QrLoginPhase.loading:
        return l10n.commonLoading;
      case QrLoginPhase.waitingScan:
        return l10n.accountWaitingScan;
      case QrLoginPhase.scanned:
        return l10n.accountScanned;
      case QrLoginPhase.authorized:
        return l10n.commonLoading;
      case QrLoginPhase.expired:
        return l10n.accountExpired;
      case QrLoginPhase.failed:
        return l10n.errorTitle;
    }
  }

  Color _statusColor(QrLoginPhase phase, RedfruitTokens tokens) {
    switch (phase) {
      case QrLoginPhase.waitingScan:
      case QrLoginPhase.scanned:
        return tokens.accent;
      case QrLoginPhase.expired:
      case QrLoginPhase.failed:
        return const Color(0xFFFF453A);
      case QrLoginPhase.idle:
      case QrLoginPhase.loading:
      case QrLoginPhase.authorized:
        return tokens.labelTertiary;
    }
  }
}

// -----------------------------------------------------------------------------
// Buttons
// -----------------------------------------------------------------------------

class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.tokens,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: SizedBox(
        key: buttonKey,
        width: 44,
        height: 44,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: LiquidGlassSurface(
              variant: GlassVariant.regular,
              borderRadius: const BorderRadius.all(Radius.circular(22)),
              child: Icon(icon, size: 18, color: tokens.labelPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    required this.buttonKey,
    required this.label,
    required this.icon,
    required this.tokens,
    required this.onTap,
  });

  final Key buttonKey;
  final String label;
  final IconData icon;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: ConstrainedBox(
        // Grow with Dynamic Type instead of clipping the primary action.
        constraints: const BoxConstraints(minHeight: 48),
        child: Material(
          color: tokens.accent,
          borderRadius: BorderRadius.circular(24),
          child: InkWell(
            key: buttonKey,
            borderRadius: BorderRadius.circular(24),
            onTap: () {
              AppHaptics.selection();
              onTap();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(icon, size: 18, color: tokens.accentOnFill),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: tokens.accentOnFill,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SecondaryButton extends StatelessWidget {
  const _SecondaryButton({
    required this.buttonKey,
    required this.label,
    required this.icon,
    required this.tokens,
    required this.onTap,
    this.busy = false,
  });

  final Key buttonKey;
  final String label;
  final IconData icon;
  final RedfruitTokens tokens;
  final VoidCallback onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: SizedBox(
        height: 44,
        child: Material(
          color: tokens.bgElevated,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            key: buttonKey,
            borderRadius: BorderRadius.circular(12),
            onTap: busy
                ? null
                : () {
                    AppHaptics.selection();
                    onTap();
                  },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  if (busy)
                    SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          tokens.accent,
                        ),
                      ),
                    )
                  else
                    Icon(icon, size: 16, color: tokens.labelPrimary),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.labelPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
