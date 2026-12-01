// SPDX-License-Identifier: GPL-3.0-only
// Riverpod graph; every provider is overridable from tests.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/bridge.dart';
import 'data/database.dart';
import 'data/secure_store.dart';

/// The Rust engine seam. Tests override this with `FakeBridge`.
final bridgeProvider = Provider<Bridge>((ref) => const FfiBridge());

/// Opened once in `main.dart` (or an in-memory instance in tests).
final databaseProvider = Provider<AppDatabase>(
  (ref) => throw UnimplementedError(
    'databaseProvider must be overridden with an AppDatabase',
  ),
);

/// Keystore-backed credential store; tests use `InMemorySecureStore`.
final secureStoreProvider = Provider<SecureStore>(
  (ref) => throw UnimplementedError(
    'secureStoreProvider must be overridden with a SecureStore',
  ),
);
