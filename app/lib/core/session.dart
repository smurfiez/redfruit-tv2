// SPDX-License-Identifier: GPL-3.0-only
// Account session shared by Home, Detail, Library, Player and Account.
//
// Credentials live only in the platform keystore; this state carries them in
// memory so cloud calls can attach them. Local Drift favourites and history are
// never touched by signing in or out.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/secure_store.dart';
import '../di.dart';

/// Immutable snapshot of the account session.
@immutable
class SessionState {
  const SessionState({
    this.restored = false,
    this.credentialsJson,
    this.displayName,
    this.avatarUrl,
  });

  /// `true` once the keystore has been read at least once.
  final bool restored;

  /// Keystore payload; `null` when signed out. Never log this value.
  final String? credentialsJson;

  final String? displayName;
  final String? avatarUrl;

  bool get signedIn => credentialsJson != null;

  SessionState copyWith({
    bool? restored,
    String? credentialsJson,
    String? displayName,
    String? avatarUrl,
    bool clearCredentials = false,
    bool clearProfile = false,
  }) {
    return SessionState(
      restored: restored ?? this.restored,
      credentialsJson:
          clearCredentials ? null : (credentialsJson ?? this.credentialsJson),
      displayName: clearProfile ? null : (displayName ?? this.displayName),
      avatarUrl: clearProfile ? null : (avatarUrl ?? this.avatarUrl),
    );
  }
}

/// Reads, writes and clears the credentials blob.
class SessionController extends StateNotifier<SessionState> {
  SessionController(this._store) : super(const SessionState());

  final SecureStore _store;

  /// Hydrates from the keystore exactly once per app run.
  Future<void> restore() async {
    if (state.restored) return;
    final credentials = await _store.readCredentials();
    if (!mounted) return;
    state = state.copyWith(restored: true, credentialsJson: credentials);
  }

  /// Persists a freshly authorised QR session.
  Future<void> signIn({
    required String credentialsJson,
    String? displayName,
    String? avatarUrl,
  }) async {
    await _store.writeCredentials(credentialsJson);
    if (!mounted) return;
    state = SessionState(
      restored: true,
      credentialsJson: credentialsJson,
      displayName: displayName,
      avatarUrl: avatarUrl,
    );
  }

  /// Attaches the profile resolved by the account screen.
  void updateProfile({String? displayName, String? avatarUrl}) {
    state = state.copyWith(displayName: displayName, avatarUrl: avatarUrl);
  }

  /// Clears credentials only — local Drift rows stay untouched.
  Future<void> signOut() async {
    await _store.clearCredentials();
    if (!mounted) return;
    state = const SessionState(restored: true);
  }
}

final sessionProvider = StateNotifierProvider<SessionController, SessionState>(
  (ref) => SessionController(ref.watch(secureStoreProvider)),
);
