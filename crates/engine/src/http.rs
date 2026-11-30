// SPDX-License-Identifier: GPL-3.0-only
// HTTP client construction (rustls + webpki-roots, no native-tls/OpenSSL).
// Ported from hongguoTV commit 101dc55 (OkHttp client policy in
// ContentRepository.kt / RemoteVideo.kt — no cookie jar on playback, redirects
// disabled on signed calls). GPL-3.0-only.

use crate::error::EngineError;
use std::time::Duration;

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
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map_err(|e| EngineError::Http(e.to_string()))
}