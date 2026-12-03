// SPDX-License-Identifier: GPL-3.0-only
//! HTTP client construction (rustls + webpki-roots, no native-tls/OpenSSL).
//! Ported from hongguoTV commit 101dc55 (OkHttp client policy in
//! ContentRepository.kt / RemoteVideo.kt — no cookie jar on playback, redirects
//! disabled on signed calls). GPL-3.0-only.

use crate::error::EngineError;
use std::time::Duration;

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
