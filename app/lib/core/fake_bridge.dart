// SPDX-License-Identifier: GPL-3.0-only
// In-memory Bridge used by widget tests and offline previews.

import 'bridge.dart';

/// A [Bridge] that answers from an in-memory table instead of Rust.
///
/// Every call is recorded in [calls] so tests can assert on the request the UI
/// actually made. Unhandled methods fail loudly rather than returning fake data.
class FakeBridge implements Bridge {
  FakeBridge({
    Map<String, Map<String, dynamic>>? responses,
    this.delay = Duration.zero,
  }) : _responses = responses ?? <String, Map<String, dynamic>>{};

  final Map<String, Map<String, dynamic>> _responses;
  final Duration delay;

  /// Recorded `(method, args)` pairs, in call order.
  final List<({String method, Map<String, dynamic> args})> calls =
      <({String method, Map<String, dynamic> args})>[];

  /// Register (or replace) the canned response for [method].
  void respond(String method, Map<String, dynamic> json) {
    _responses[method] = json;
  }

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic> args = const <String, dynamic>{},
  ]) async {
    calls.add((method: method, args: args));
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    final response = _responses[method];
    if (response == null) {
      throw StateError('FakeBridge has no response for "$method"');
    }
    return response;
  }

  @override
  Future<String> ping() async => 'pong';
}
