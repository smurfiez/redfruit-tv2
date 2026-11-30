// SPDX-License-Identifier: GPL-3.0-only
// Localhost CENC stream proxy: serve the decrypted header + AES-CTR samples over HTTP.
// Port of RemoteVideo.kt / MediaCrypto (hongguoTV commit 101dc55). GPL-3.0-only.

use crate::crypto::media_crypto::{decrypt, Prepared};
use crate::error::EngineError;
use axum::extract::Query;
use axum::http::{header, StatusCode};
use axum::response::IntoResponse;
use axum::routing::get;
use axum::Router;
use serde::Deserialize;
use std::sync::Arc;

#[derive(Clone)]
pub struct StreamState {
    pub prepared: Arc<Prepared>,
    pub key: Option<Arc<[u8; 16]>>,
    /// Full decrypted source bytes (header + samples) for simple range serving.
    pub full: Arc<Vec<u8>>,
}

#[derive(Deserialize)]
pub struct Range {
    /// Byte range `start-end` (inclusive).
    pub range: Option<String>,
}

/// Produce the decrypted bytes for a `start..end` window (end exclusive) from the source.
pub fn decrypt_window(
    source: &[u8],
    start: i64,
    end: i64,
    key: Option<&[u8; 16]>,
    prepared: &Prepared,
) -> Result<Vec<u8>, EngineError> {
    if start < 0 || end < start || end as usize > source.len() {
        return Err(EngineError::InvalidModel("bad range".into()));
    }
    decrypt(&source[start as usize..end as usize], start, key, prepared)
}

async fn serve(Query(q): Query<Range>, axum::extract::State(st): axum::extract::State<StreamState>) -> impl IntoResponse {
    let (start, end) = match q.range.as_deref().and_then(parse_range) {
        Some(r) => r,
        None => (0, st.full.len() as i64),
    };
    match decrypt_window(&st.full, start, end, st.key.as_deref(), &st.prepared) {
        Ok(bytes) => (
            StatusCode::PARTIAL_CONTENT,
            [(header::CONTENT_TYPE, "video/mp4".to_string())],
            bytes,
        )
            .into_response(),
        Err(_) => (StatusCode::RANGE_NOT_SATISFIABLE, "bad range".to_string()).into_response(),
    }
}

fn parse_range(s: &str) -> Option<(i64, i64)> {
    let s = s.strip_prefix("bytes=")?;
    let (a, b) = s.split_once('-')?;
    let start: i64 = a.parse::<i64>().ok()?;
    let end: i64 = if b.is_empty() { i64::MAX } else { b.parse::<i64>().ok()? + 1 };
    Some((start, end))
}

/// Build the stream proxy router.
pub fn router(state: StreamState) -> Router {
    Router::new().route("/stream", get(serve)).with_state(state)
}