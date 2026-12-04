// SPDX-License-Identifier: GPL-3.0-only
// App-wide static phone-search receiver: one LAN session, one 400 ms poll.
//
// The TV owns the vendor search, so a query typed on the phone is searched
// here and its result snapshot is published back to the phone page. A pick
// (a series tapped on the phone) never searches: it surfaces as state so the
// app root can open the player on the TV.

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
    this.lastPick,
    this.pickSeq = 0,
  });

  /// The static QR session, or `null` until the LAN address is known.
  final PhoneInputSessionDto? session;

  /// No RFC1918 address or the engine refused to start the server.
  final bool unavailable;

  /// Series the user tapped on the phone page.
  final PhoneInputPickDto? lastPick;

  /// Monotonic counter: every delivered pick bumps it by one.
  final int pickSeq;

  static const Object _noChange = Object();

  PhoneSearchReceiverState copyWith({
    PhoneInputSessionDto? session,
    bool? unavailable,
    Object? lastPick = _noChange,
    int? pickSeq,
  }) {
    return PhoneSearchReceiverState(
      session: session ?? this.session,
      unavailable: unavailable ?? this.unavailable,
      lastPick: identical(lastPick, _noChange)
          ? this.lastPick
          : lastPick as PhoneInputPickDto?,
      pickSeq: pickSeq ?? this.pickSeq,
    );
  }
}

/// Starts the static engine receiver once and drains its deliveries.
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

  /// Newest query the phone submitted; an older answer is dropped.
  int _searchSeq = 0;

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
      if (_disposed || poll == null) return;
      // A pick that shares the poll with a query must not wait behind the
      // vendor search's network round trip, so it is handled first.
      final PhoneInputPickDto? pick = poll.pick;
      if (pick != null) {
        state = state.copyWith(lastPick: pick, pickSeq: state.pickSeq + 1);
      }
      final PhoneInputQueryDto? query = poll.query;
      if (query != null) {
        final String trimmed = query.query.trim();
        if (trimmed.isNotEmpty) {
          await _runSearch(token, query.seq, trimmed);
        }
      }
    } catch (_) {
      // One failed poll must never kill the receiver; the next tick retries.
    } finally {
      _pollingNow = false;
    }
  }

  /// Searches for the phone and publishes the snapshot it polls for.
  ///
  /// The TV's own search state is untouched: results belong to the phone. A
  /// slower answer for an older query is dropped so the phone never sees a
  /// stale snapshot overwrite a newer one.
  Future<void> _runSearch(String token, int seq, String query) async {
    final int searchSeq = ++_searchSeq;
    List<PhoneResultItemDto> items = const <PhoneResultItemDto>[];
    String? error;
    try {
      final CatalogPageDto page = await _ref
          .read(bridgeProvider)
          .search(query: query, page: 1);
      if (_disposed || searchSeq != _searchSeq) return;
      items = page.items
          .take(20)
          .map(
            (SeriesCardDto card) => PhoneResultItemDto(
              seriesId: card.id,
              title: card.title,
              coverUrl: card.coverUrl,
              episodeCount: card.episodeCount,
              firstEpisodeId: card.firstEpisodeId ?? '',
            ),
          )
          .toList(growable: false);
    } catch (caught) {
      if (_disposed || searchSeq != _searchSeq) return;
      error = '$caught';
    }
    try {
      await _ref
          .read(bridgeProvider)
          .publishPhoneResults(
            token: token,
            seq: seq,
            items: items,
            error: error,
          );
    } catch (_) {
      // A failed publish is a lost snapshot, not a reason to stop polling.
    }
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
