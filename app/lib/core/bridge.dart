// SPDX-License-Identifier: GPL-3.0-only
// Dart seam over the Rust engine. Nothing here talks to the network directly:
// every upstream call is delegated to Rust through the generated FRB bindings.

import 'dart:convert';

import '../bridge/api.dart' as ffi;

/// JSON-in / JSON-out client for the Rust engine.
///
/// Implementations must never call upstream hosts themselves; the engine owns
/// all networking, signing and decryption.
abstract class Bridge {
  /// Dispatch one engine method. [args] is JSON-encoded for Rust.
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic> args = const <String, dynamic>{},
  ]);

  /// Liveness probe: returns `"pong"` when the Rust side is loaded.
  Future<String> ping();
}

/// Production bridge backed by the generated FFI bindings.
class FfiBridge implements Bridge {
  const FfiBridge();

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic> args = const <String, dynamic>{},
  ]) async {
    final raw = await ffi.call(method: method, args: jsonEncode(args));
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    return <String, dynamic>{'value': decoded};
  }

  @override
  Future<String> ping() async => ffi.ping();
}
