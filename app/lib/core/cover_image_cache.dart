// SPDX-License-Identifier: GPL-3.0-only
// Shared cover-URL cache: rotating CDN signatures are stripped from the key so
// Flutter's in-memory image cache reuses one loopback URL per cover.

import 'dart:collection';

import 'bridge.dart';

/// Maximum number of normalized cover URLs remembered per [Bridge].
const int coverCacheMaxEntries = 1000;

/// Query params that rotate on every upstream response. Mirrors the `EPHEMERAL`
/// list in `ImageCache::normalize_url` (Rust) exactly — do not change one side
/// without the other.
const Set<String> _ephemeralParams = <String>{
  'x-expires',
  'x-signature',
  'x-orig-authkey',
  'x-orig-expires',
  'x-orig-sign',
  'lk3s',
  'rk3s',
  'from',
};

/// Strip the eight rotating signature params from [rawUrl], keeping scheme,
/// host, explicit port, path and the remaining query params in their original
/// order.
///
/// Mirrors Rust's `ImageCache::normalize_url`: a URL that does not parse, or
/// that carries no ephemeral param, is returned unchanged.
String normalizeCoverUrl(String rawUrl) {
  final Uri parsed;
  try {
    parsed = Uri.parse(rawUrl);
  } on FormatException {
    return rawUrl;
  }

  final query = parsed.query;
  final pairs = query.isEmpty ? const <String>[] : query.split('&');
  bool isEphemeral(String pair) {
    final key = pair.split('=').first.toLowerCase();
    return _ephemeralParams.contains(key);
  }

  if (!pairs.any(isEphemeral)) return rawUrl;

  final normalized = StringBuffer()
    ..write(parsed.scheme)
    ..write('://')
    ..write(parsed.host);
  // `Uri.hasPort` is false for an implicit or explicit default port, matching
  // Rust's `Url::port()`.
  if (parsed.hasPort) {
    normalized
      ..write(':')
      ..write(parsed.port);
  }
  final path = parsed.path;
  // Rust's URL parser normalizes a bare host to path "/".
  normalized.write(path.isEmpty ? '/' : path);

  final kept = pairs.where((pair) => !isEphemeral(pair)).toList();
  if (kept.isNotEmpty) {
    normalized
      ..write('?')
      ..write(kept.join('&'));
  }
  return normalized.toString();
}

/// Per-[Bridge] LRU of normalized cover URL -> loopback proxy URL.
///
/// The cache is an [Expando] keyed by the bridge instance, so separate
/// `FakeBridge`s in tests (and a replaced bridge at runtime) never share state.
class CoverImageCache {
  CoverImageCache._();

  static final Expando<LinkedHashMap<String, String>> _caches =
      Expando<LinkedHashMap<String, String>>('coverImageCache');
  static final Expando<Map<String, Future<String>>> _inFlight =
      Expando<Map<String, Future<String>>>('coverImageCacheInFlight');
  static final Expando<int> _generations =
      Expando<int>('coverImageCacheGeneration');

  static LinkedHashMap<String, String> _store(Bridge bridge) =>
      _caches[bridge] ??= LinkedHashMap<String, String>();

  static Map<String, Future<String>> _pending(Bridge bridge) =>
      _inFlight[bridge] ??= <String, Future<String>>{};

  /// Synchronous lookup by [normalizeCoverUrl]; also refreshes LRU order.
  static String? peek(Bridge bridge, String rawUrl) {
    final key = normalizeCoverUrl(rawUrl);
    final cache = _store(bridge);
    final hit = cache[key];
    if (hit == null) return null;
    cache
      ..remove(key)
      ..[key] = hit;
    return hit;
  }

  /// Return the cached loopback URL, or ask [bridge] once for this cover.
  ///
  /// Concurrent calls for the same normalized key share one in-flight future,
  /// so two rotating CDN signatures resolve to the exact same proxy URL and
  /// Flutter's image cache can hit in RAM with no loopback round-trip.
  static Future<String> resolve(Bridge bridge, String rawUrl) {
    final key = normalizeCoverUrl(rawUrl);
    final cache = _store(bridge);
    final hit = cache[key];
    if (hit != null) {
      cache
        ..remove(key)
        ..[key] = hit;
      return Future<String>.value(hit);
    }

    final pending = _pending(bridge);
    final existing = pending[key];
    if (existing != null) return existing;

    final generation = _generations[bridge] ?? 0;
    final future = bridge.imageProxyUrl(rawHttpsUrl: rawUrl).then(
      (String url) {
        pending.remove(key);
        // An explicit clear during the fetch must not resurrect a stale URL.
        if ((_generations[bridge] ?? 0) == generation) {
          _remember(cache, key, url);
        }
        return url;
      },
      onError: (Object error, StackTrace stack) {
        pending.remove(key);
        return Future<String>.error(error, stack);
      },
    );
    pending[key] = future;
    return future;
  }

  /// Drop all cached proxy URLs (and in-flight calls) for [bridge].
  static void clear(Bridge bridge) {
    _caches[bridge]?.clear();
    _inFlight[bridge]?.clear();
    _generations[bridge] = (_generations[bridge] ?? 0) + 1;
  }

  static void _remember(
    LinkedHashMap<String, String> cache,
    String key,
    String url,
  ) {
    cache
      ..remove(key)
      ..[key] = url;
    while (cache.length > coverCacheMaxEntries) {
      cache.remove(cache.keys.first);
    }
  }
}
