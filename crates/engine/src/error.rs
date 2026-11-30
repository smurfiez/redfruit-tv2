// SPDX-License-Identifier: GPL-3.0-only
// Error model for the Redfruit TV engine.
// Ported from hongguoTV commit 101dc55 (error taxonomy in ContentRepository.kt /
// PlaybackDeviceSession.kt). GPL-3.0-only.

/// Typed error surface for every engine operation.
///
/// Rules honoured here (master plan §3): no secrets in messages, empty upstream
/// 200 is `EmptyResponse` (never `Ok(empty)`), and upstream business rejections
/// keep their numeric code so callers can branch without string parsing.
#[derive(Debug, Clone, thiserror::Error)]
pub enum EngineError {
    #[error("network error: {0}")]
    Http(String),
    #[error("upstream rejected request (code {code})")]
    UpstreamRejected { code: i32 },
    #[error("upstream returned an empty response")]
    EmptyResponse,
    #[error("rate limited by upstream")]
    RateLimited { retry_after_secs: Option<u64> },
    #[error("invalid upstream model: {0}")]
    InvalidModel(String),
    #[error("no playable stream rendition available")]
    NoPlayableSource,
    #[error("media decryption failed: {0}")]
    Crypto(String),
    #[error("authentication required")]
    AuthRequired,
    #[error("request cancelled")]
    Cancelled,
    #[error("request timed out")]
    Timeout,
}

impl EngineError {
    /// The upstream business code carried by `UpstreamRejected`, if any.
    pub fn upstream_code(&self) -> Option<i32> {
        match self {
            EngineError::UpstreamRejected { code } => Some(*code),
            _ => None,
        }
    }
}