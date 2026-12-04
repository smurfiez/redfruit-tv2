// SPDX-License-Identifier: GPL-3.0-only
// QR login state machine: begin a session, poll it every 2 s, sign in once.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/bridge.dart';
import '../../core/session.dart';

/// Stable Rust account error markers, independent of localized UI text.
const accountNotProvisionedErrorMarker = 'AccountNotProvisioned';
const accountSessionExpiredErrorMarker = 'AccountSessionExpired';

bool isAccountNotProvisionedError(Object error) =>
    error.toString().contains(accountNotProvisionedErrorMarker);

bool isAccountSessionExpiredError(Object error) =>
    error.toString().contains(accountSessionExpiredErrorMarker);

/// Where the QR sign-in flow currently stands.
enum QrLoginPhase {
  /// Nothing started yet.
  idle,

  /// `qrBegin` is in flight.
  loading,

  /// QR visible, waiting for the phone to scan it.
  waitingScan,

  /// The phone scanned the code and the user must confirm there.
  scanned,

  /// Credentials arrived and are already in the keystore.
  authorized,

  /// The QR timed out; the user must refresh it.
  expired,

  /// `qrBegin` / `qrPoll` failed; the user can retry.
  failed,
}

/// Owns the QR login lifecycle for `AccountScreen`.
///
/// A single chained timer drives polling, so at most one `qrPoll` is ever in
/// flight and both a terminal phase and [dispose] cancel it immediately.
/// `credentialsJson` only travels from the bridge into [SessionController]; it
/// is never stored on this object, logged or rendered.
class AccountController extends ChangeNotifier {
  AccountController(
    this._bridge,
    this._session, {
    this.pollInterval = const Duration(seconds: 2),
  });

  final Bridge _bridge;
  final SessionController _session;

  /// Delay between two `qrPoll` calls.
  final Duration pollInterval;

  QrLoginPhase _phase = QrLoginPhase.idle;
  QrSessionDto? _qr;
  AccountProfileDto? _profile;
  bool _cloudAccountNotProvisioned = false;
  bool _busy = false;
  bool _disposed = false;
  Timer? _timer;

  QrLoginPhase get phase => _phase;

  /// The current QR session, `null` before the first `qrBegin` answers.
  QrSessionDto? get qr => _qr;

  AccountProfileDto? get profile => _profile;

  /// Whether Rust reported that this login has no cloud account yet.
  bool get cloudAccountNotProvisioned => _cloudAccountNotProvisioned;

  /// `true` while a poll is scheduled or running.
  bool get polling => _timer != null || _busy;

  bool get _live =>
      _phase == QrLoginPhase.loading ||
      _phase == QrLoginPhase.waitingScan ||
      _phase == QrLoginPhase.scanned;

  /// Validates restored credentials and refreshes their cloud profile.
  ///
  /// Only a definite session-expired marker clears restored credentials. A
  /// network failure or an unprovisioned cloud account leaves the login intact.
  Future<void> validateRestoredSession(String? credentialsJson) async {
    if (_disposed || credentialsJson == null) return;
    await _loadProfile(credentialsJson, signOutOnExpired: true);
  }

  /// Begins (or restarts) the QR session and starts polling.
  Future<void> begin() async {
    if (_disposed) return;
    _cancelTimer();
    _phase = QrLoginPhase.loading;
    _qr = null;
    _notify();
    try {
      final session = await _bridge.qrBegin();
      if (_disposed) return;
      _qr = session;
      _phase = QrLoginPhase.waitingScan;
      _notify();
      _scheduleTick();
    } catch (_) {
      if (_disposed) return;
      _phase = QrLoginPhase.failed;
      _notify();
    }
  }

  /// Cancels polling without touching the phase.
  ///
  /// Called when the screen goes away or the session is already signed in.
  void stop() => _cancelTimer();

  /// Runs one poll; exposed so a retry can reuse the same code path.
  Future<void> pollOnce() async {
    final qr = _qr;
    if (_disposed || qr == null || _busy) return;
    _busy = true;
    try {
      final status = await _bridge.qrPoll(sessionToken: qr.sessionToken);
      if (_disposed) return;
      await _applyStatus(status);
    } catch (_) {
      if (_disposed) return;
      _phase = QrLoginPhase.failed;
      _cancelTimer();
      _notify();
    } finally {
      _busy = false;
      if (!_disposed && !_live) _cancelTimer();
    }
  }

  Future<void> _applyStatus(QrStatusDto status) async {
    final state = status.state.toLowerCase();
    if (state.contains('expire')) {
      _phase = QrLoginPhase.expired;
      _cancelTimer();
      _notify();
      return;
    }
    if (state.contains('reject')) {
      _phase = QrLoginPhase.failed;
      _cancelTimer();
      _notify();
      return;
    }
    if (state.startsWith('author')) {
      await _completeSignIn(status.credentialsJson);
      return;
    }
    if (state.contains('scan')) {
      if (_phase != QrLoginPhase.scanned) {
        _phase = QrLoginPhase.scanned;
        _notify();
      }
      return;
    }
    if (_phase != QrLoginPhase.waitingScan) {
      _phase = QrLoginPhase.waitingScan;
      _notify();
    }
  }

  Future<void> _completeSignIn(String? credentialsJson) async {
    _cancelTimer();
    if (credentialsJson == null || credentialsJson.isEmpty) {
      _phase = QrLoginPhase.failed;
      _notify();
      return;
    }
    await _session.signIn(credentialsJson: credentialsJson);
    if (_disposed) return;
    _profile = null;
    _cloudAccountNotProvisioned = false;
    _phase = QrLoginPhase.authorized;
    _notify();
    await _loadProfile(credentialsJson);
  }

  Future<void> _loadProfile(
    String credentialsJson, {
    bool signOutOnExpired = false,
  }) async {
    try {
      final profile = await _bridge.accountProfile(
        credentialsJson: credentialsJson,
      );
      if (_disposed) return;
      _profile = profile;
      _cloudAccountNotProvisioned = false;
      _session.updateProfile(
        displayName: profile.name,
        avatarUrl: profile.avatarUrl,
      );
      _notify();
    } catch (error) {
      if (_disposed) return;
      if (signOutOnExpired && isAccountSessionExpiredError(error)) {
        _profile = null;
        _cloudAccountNotProvisioned = false;
        await _session.signOut();
        if (_disposed) return;
        _notify();
        return;
      }
      _cloudAccountNotProvisioned = isAccountNotProvisionedError(error);
      _notify();
      // Other profile failures are cosmetic — the credentials stay persisted.
    }
  }

  void _scheduleTick() {
    _cancelTimer();
    if (_disposed || !_live) return;
    _timer = Timer(pollInterval, () {
      _timer = null;
      unawaited(_tick());
    });
  }

  Future<void> _tick() async {
    await pollOnce();
    if (_disposed || !_live) return;
    _scheduleTick();
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimer();
    super.dispose();
  }
}
