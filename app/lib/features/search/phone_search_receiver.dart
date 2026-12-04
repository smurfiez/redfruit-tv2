// SPDX-License-Identifier: GPL-3.0-only
// App-wide static phone-search receiver: one LAN session, one 400 ms poll.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/lan_ip.dart';
import '../../di.dart';

/// Immutable snapshot of the always-on phone-input session.
class PhoneSearchReceiverState {
  const PhoneSearchReceiverState({
    this.session,
    this.unavailable = false,
    this.lastQuery,
    this.seq = 0,
  });

  /// The static QR session, or `null` until the LAN address is known.
  final PhoneInputSessionDto? session;

  /// No RFC1918 address or the engine refused to start the server.
  final bool unavailable;

  /// Most recent non-empty answer typed on the phone.
  final String? lastQuery;

  /// Monotonic counter: every delivered answer bumps it by one.
  final int seq;

  static const Object _noChange = Object();

  PhoneSearchReceiverState copyWith({
    PhoneInputSessionDto? session,
    bool? unavailable,
    Object? lastQuery = _noChange,
    int? seq,
  }) {
    return PhoneSearchReceiverState(
      session: session ?? this.session,
      unavailable: unavailable ?? this.unavailable,
      lastQuery: identical(lastQuery, _noChange)
          ? this.lastQuery
          : lastQuery as String?,
      seq: seq ?? this.seq,
    );
  }
}

/// Starts the static engine receiver once and drains its latest answer.
///
/// Disposing this controller cancels the timer but deliberately leaves the
/// engine server running: the receiver is a device-wide capability, not a
/// property of whichever screen happens to be visible.
class PhoneSearchReceiverController
    extends StateNotifier<PhoneSearchReceiverState> {
  PhoneSearchReceiverController(this._ref)
    : super(const PhoneSearchReceiverState());

  final Ref _ref;

  Timer? _poll;
  bool _starting = false;
  bool _started = false;
  bool _polling = false;
  bool _pollingNow = false;
  bool _disposed = false;
  int _claimedSeq = -1;

  /// Idempotent: safe to call from the app root and from every search screen.
  void ensureStarted() {
    if (_started || _starting || _disposed) return;
    _starting = true;
    unawaited(_start());
  }

  Future<void> _start() async {
    String? ip;
    try {
      ip = await _ref.read(lanIpv4Provider.future);
    } catch (_) {
      ip = null;
    }
    _starting = false;
    if (_disposed) return;
    if (ip == null || ip.isEmpty) {
      state = state.copyWith(unavailable: true);
      return;
    }

    try {
      final PhoneInputSessionDto session = await _ref
          .read(bridgeProvider)
          .startPhoneInput(lanIpv4: ip);
      if (_disposed) return;
      _started = true;
      state = state.copyWith(session: session, unavailable: false);
      _startPolling(session.token);
    } catch (_) {
      if (!_disposed) state = state.copyWith(unavailable: true);
    }
  }

  void _startPolling(String token) {
    if (_polling || _disposed) return;
    _polling = true;
    _poll = Timer.periodic(
      const Duration(milliseconds: 400),
      (_) => unawaited(_pollOnce(token)),
    );
  }

  Future<void> _pollOnce(String token) async {
    if (_disposed || _pollingNow) return;
    _pollingNow = true;
    try {
      final PhoneInputPollDto? poll = await _ref
          .read(bridgeProvider)
          .pollPhoneInput(token: token);
      if (_disposed) return;
      // Compile shim for this task: only typed queries travel through the
      // receiver; taps (`poll.pick`) are wired in the follow-up task.
      final String? answer = poll?.query?.query;
      if (answer == null) return;
      final String trimmed = answer.trim();
      if (trimmed.isEmpty) return;
      state = state.copyWith(lastQuery: trimmed, seq: state.seq + 1);
    } catch (_) {
      // One failed poll must never kill the receiver; the next tick retries.
    } finally {
      _pollingNow = false;
    }
  }

  /// Claim one delivery so exactly one consumer acts on a given [seq].
  ///
  /// The app-level listener (navigation) and a standalone [PhoneInputCard]
  /// (direct callback) both call this; whichever gets there first wins.
  bool claimDelivery(int seq) {
    if (_claimedSeq >= seq) return false;
    _claimedSeq = seq;
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _poll = null;
    super.dispose();
  }
}

/// Globally available phone-search session; never scoped to one route.
final phoneSearchReceiverProvider =
    StateNotifierProvider<PhoneSearchReceiverController, PhoneSearchReceiverState>(
  (ref) => PhoneSearchReceiverController(ref),
);
