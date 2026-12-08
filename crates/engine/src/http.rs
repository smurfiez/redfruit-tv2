// SPDX-License-Identifier: GPL-3.0-only
//! HTTP client construction (rustls + webpki-roots, no native-tls/OpenSSL).
//! Ported from hongguoTV commit 101dc55 (OkHttp client policy in
//! ContentRepository.kt / RemoteVideo.kt — no cookie jar on playback, redirects
//! disabled on signed calls). GPL-3.0-only.

use crate::error::EngineError;
use std::time::Duration;

/// The shared upstream request timeout, in milliseconds.
///
/// Matches `REQUEST_TIMEOUT_MS` in the Kotlin app and the previous hardcoded
/// `8_000` at every `build_http_client` call site (playback resolver,
/// identity registration, CLI commands, the FFI engine). Hoisted here so a
/// retry policy (catalog P3-5) can budget against one number instead of
/// letting per-site deadlines drift.
pub const REQUEST_TIMEOUT_MS: u64 = 8_000;

/// A lightweight HTTP client alias for the upstream API client.
///
/// Re-export reqwest::Client as `HttpClient` so catalog modules can use it
/// without a direct reqwest dependency (the real client is built in http).
pub type HttpClient = reqwest::Client;

/// Build a `reqwest::Client` for upstream calls.
///
/// Hard requirements (master plan §5): rustls-tls with webpki-roots (never
/// `danger_accept_invalid_certs`), cookies disabled by default (no `CookieJar`
/// on playback endpoints), and redirects NOT followed automatically (signed /
/// auth calls must observe the 3xx themselves, matching Kotlin).
pub fn build_http_client(timeout_ms: u64) -> Result<reqwest::Client, EngineError> {
    // reqwest has NO cookie jar unless the `cookies` feature + `cookie_store`
    // are enabled, so the default client already satisfies "no CookieJar".
    reqwest::Client::builder()
        .timeout(Duration::from_millis(timeout_ms))
        // Signed calls and the passport login must observe a 3xx themselves.
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map_err(|e| EngineError::BuildClient(e.to_string()))
}

/// `Retry-After` in whole seconds, when the upstream sent a usable value.
///
/// Used by [`crate::scope::RequestScope`] for 429 answers so a caller can back
/// off with the upstream's own number. `playback/resolver.rs` keeps its own
/// private copy of this parse (out of this change's scope); fold it into here
/// when that file is next touched.
pub(crate) fn retry_after(response: &reqwest::Response) -> Option<u64> {
    response
        .headers()
        .get(reqwest::header::RETRY_AFTER)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.trim().parse::<u64>().ok())
}

/// Build a `reqwest::Client` for unsigned CDN media fetches (header probes).
///
/// reqwest has NO cookie jar unless the `cookies` feature + `cookie_store` are
/// enabled, so the default client already satisfies "no CookieJar"; rustls-tls
/// with webpki-roots (never native-tls/OpenSSL) is inherited from the
/// crate-level feature configuration. Follows CDN edge redirects
/// (301/302/303/307/308) up to 10 hops.
pub fn build_media_http_client(timeout_ms: u64) -> Result<reqwest::Client, EngineError> {
    reqwest::Client::builder()
        .timeout(Duration::from_millis(timeout_ms))
        .redirect(reqwest::redirect::Policy::limited(10))
        .build()
        .map_err(|e| EngineError::BuildClient(e.to_string()))
}
