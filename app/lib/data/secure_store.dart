// SPDX-License-Identifier: GPL-3.0-only
// Credential storage that survives Android 7's broken Keystore entries and
// keeps iOS keychain items bound to this device.

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Seam over the platform keystore.
abstract class SecureStore {
  Future<String?> readCredentials();
  Future<void> writeCredentials(String credentialsJson);
  Future<void> clearCredentials();
}

/// Platform implementation with the Android 7 recovery rule.
///
/// A corrupted Keystore entry (BadPadding / AEADBadTag / KeyStoreException) is
/// never fatal: the credentials key is deleted and `null` is returned, leaving
/// Drift favourites and history untouched.
///
/// On iOS the item is written with `first_unlock_this_device` so it survives a
/// reboot before first unlock (background refresh) but never migrates to a new
/// device or syncs through iCloud.
class PlatformSecureStore implements SecureStore {
  PlatformSecureStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              // v11 defaults to AES-GCM data keys wrapped by an RSA-OAEP
              // Keystore key — the Android 7 stack we need.
              aOptions: AndroidOptions(resetOnError: false),
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            );

  static const String _credKey = 'redfruit_credentials_v1';

  final FlutterSecureStorage _storage;

  @override
  Future<String?> readCredentials() async {
    try {
      return await _storage.read(key: _credKey);
    } on PlatformException {
      await _clearQuietly();
      return null;
    }
  }

  @override
  Future<void> writeCredentials(String credentialsJson) =>
      _storage.write(key: _credKey, value: credentialsJson);

  @override
  Future<void> clearCredentials() => _clearQuietly();

  Future<void> _clearQuietly() async {
    try {
      await _storage.delete(key: _credKey);
    } on PlatformException {
      // The entry is already unreadable; nothing left to clean.
    }
  }
}

/// Historical Android name; kept so existing references compile unchanged.
class AndroidSecureStore extends PlatformSecureStore {
  AndroidSecureStore({super.storage});
}

/// In-memory store for tests.
class InMemorySecureStore implements SecureStore {
  InMemorySecureStore([this._value]);

  String? _value;

  @override
  Future<String?> readCredentials() async => _value;

  @override
  Future<void> writeCredentials(String credentialsJson) async {
    _value = credentialsJson;
  }

  @override
  Future<void> clearCredentials() async => _value = null;
}
