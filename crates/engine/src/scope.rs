// SPDX-License-Identifier: GPL-3.0-only
// Request deadline + cancellation scope.
// Ported from hongguoTV commit 101dc55 (RequestScope.kt, ContentRepository.kt:989
// — foreground 8s / speculative 2s). GPL-3.0-only.

use crate::error::EngineError;
use crate::http::{retry_after, HttpClient};
use futures_util::StreamExt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tokio::time::Instant;

/// Foreground requests get 8s, speculative prefetch gets 2s (ContentRepository.kt:989).
/// The foreground deadline is the one shared request timeout so a caller's
/// scope budget and the client's own timeout cannot drift apart.
const FOREGROUND_DEADLINE: Duration = Duration::from_millis(crate::http::REQUEST_TIMEOUT_MS);
const SPECULATIVE_DEADLINE: Duration = Duration::from_secs(2);

/// Hard cap on any body read through [`RequestScope`], enforced *while* the
/// body streams in. It is the largest legitimate upstream payload (the catalog
/// feed limit); a hostile or garbled 100 MB body is refused at the cap instead
/// of being fully buffered on a 1.6 GB device.
pub const MAX_BODY_BYTES: usize = 16 * 1024 * 1024;

/// A cloneable deadline + cancellation handle shared across a request's sub-operations.
#[derive(Clone)]
pub struct RequestScope {
    deadline: Instant,
    cancelled: Arc<AtomicBool>,
}

impl RequestScope {
    /// 8 second deadline (matches ContentRepository.kt:989).
    pub fn foreground() -> Self {
        Self::with_timeout(FOREGROUND_DEADLINE)
    }

    /// 2 second deadline (matches ContentRepository.kt:989).
    pub fn speculative() -> Self {
        Self::with_timeout(SPECULATIVE_DEADLINE)
    }

    pub fn with_timeout(dur: Duration) -> Self {
        Self {
            deadline: Instant::now() + dur,
            cancelled: Arc::new(AtomicBool::new(false)),
        }
    }

    /// Mark this scope (and every clone) cancelled.
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
    }

    /// Remaining time until the deadline, or a typed error if cancelled/expired.
    pub fn remaining(&self) -> Result<Duration, EngineError> {
        if self.cancelled.load(Ordering::SeqCst) {
            return Err(EngineError::Cancelled);
        }
        let now = Instant::now();
        if now >= self.deadline {
            return Err(EngineError::Timeout);
        }
        Ok(self.deadline - now)
    }

    /// Ensure the scope is still live (not cancelled, not expired).
    pub fn ensure_active(&self) -> Result<(), EngineError> {
        self.remaining().map(|_| ())
    }

    /// Perform one upstream fetch bounded by this scope's deadline.
    ///
    /// GET when `body` is `None`, POST with a JSON body otherwise. Redirects are
    /// never auto-followed (the client is built with a `none` policy), so a 3xx
    /// surfaces as `UpstreamRejected` for the caller to inspect.
    pub async fn sign_and_fetch(
        &self,
        client: &HttpClient,
        url: &str,
        body: Option<&str>,
    ) -> Result<String, EngineError> {
        Ok(self.sign_and_fetch_with(client, url, body, &[]).await?.text)
    }

    /// Like [`RequestScope::sign_and_fetch`], but returns the status and any
    /// `Set-Cookie` headers too, and sends caller headers (e.g. an account
    /// `Cookie`). Used by the passport login flow, which has to observe
    /// redirects and cookies rather than a 200 body.
    pub async fn sign_and_fetch_with(
        &self,
        client: &HttpClient,
        url: &str,
        body: Option<&str>,
        headers: &[(String, String)],
    ) -> Result<Fetch, EngineError> {
        self.ensure_active()?;
        let remaining = self.remaining()?;

        let mut request = match body {
            Some(payload) => client
                .post(url)
                .header(reqwest::header::CONTENT_TYPE, "application/json")
                .body(payload.to_string()),
            None => client.get(url),
        }
        .header(reqwest::header::ACCEPT, "application/json");
        for (name, value) in headers {
            request = request.header(name.as_str(), value.as_str());
        }

        let response = match tokio::time::timeout(remaining, request.send()).await {
            Err(_) => return Err(EngineError::Timeout),
            Ok(Err(e)) if e.is_timeout() => {
                return Err(EngineError::RequestTimeout(url.to_string()))
            }
            Ok(Err(e)) if e.is_connect() || e.is_body() || e.is_request() || e.is_decode() => {
                return Err(EngineError::TransientNetwork(e.to_string()))
            }
            Ok(Err(e)) => return Err(EngineError::Http(e.to_string())),
            Ok(Ok(response)) => response,
        };

        let status = response.status();
        if status.as_u16() == 429 {
            return Err(EngineError::RateLimited {
                retry_after_secs: retry_after(&response),
            });
        }
        let set_cookies: Vec<String> = response
            .headers()
            .get_all(reqwest::header::SET_COOKIE)
            .iter()
            .filter_map(|v| v.to_str().ok().map(|s| s.to_string()))
            .collect();
        let location = response
            .headers()
            .get(reqwest::header::LOCATION)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());
        if !status.is_success() && !status.is_redirection() {
            return Err(EngineError::UpstreamRejected {
                code: i32::from(status.as_u16()),
            });
        }

        let text = self.read_body(response).await?;
        Ok(Fetch {
            status: status.as_u16(),
            location,
            set_cookies,
            text,
        })
    }

    /// Read an accepted response's body under the scope deadline.
    ///
    /// `Response::text` has no size cap and is bounded only by the client's own
    /// timeout, so a speculative 2s fetch could spend the full 8s reading a body
    /// (P3-4). Streaming keeps both bounds: every chunk waits no longer than the
    /// scope has left, and the buffer stops at [`MAX_BODY_BYTES`].
    async fn read_body(&self, response: reqwest::Response) -> Result<String, EngineError> {
        let capacity = response
            .content_length()
            .unwrap_or(0)
            .min(MAX_BODY_BYTES as u64) as usize;
        let mut stream = response.bytes_stream();
        let mut body: Vec<u8> = Vec::with_capacity(capacity);
        loop {
            let chunk = match tokio::time::timeout(self.remaining()?, stream.next()).await {
                Err(_) => return Err(EngineError::Timeout),
                Ok(None) => break,
                Ok(Some(Err(error))) => return Err(body_error(error)),
                Ok(Some(Ok(chunk))) => chunk,
            };
            if body.len() + chunk.len() > MAX_BODY_BYTES {
                return Err(EngineError::InvalidModel(
                    "response body exceeds the size limit".into(),
                ));
            }
            body.extend_from_slice(&chunk);
        }
        // Upstream bodies are UTF-8 JSON; a stray invalid byte is replaced rather
        // than turning an otherwise usable page into a transport error.
        Ok(String::from_utf8_lossy(&body).into_owned())
    }
}

/// A failure while reading an accepted response's body is the device dropping
/// mid-transfer (exactly what a swapping TV produces), not an upstream
/// rejection — keep it transient so host rotation is not bypassed by a
/// mid-body reset (P3-4).
fn body_error(error: reqwest::Error) -> EngineError {
    if error.is_timeout() {
        return EngineError::RequestTimeout("response body".into());
    }
    if error.is_body() || error.is_request() || error.is_decode() {
        return EngineError::TransientNetwork(error.to_string());
    }
    EngineError::Http(error.to_string())
}

/// One upstream response, including the transport metadata login flows need.
#[derive(Clone, Debug, Default)]
pub struct Fetch {
    pub status: u16,
    /// `Location` header (redirects are never auto-followed).
    pub location: Option<String>,
    pub set_cookies: Vec<String>,
    pub text: String,
}
