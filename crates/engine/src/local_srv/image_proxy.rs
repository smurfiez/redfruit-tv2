// SPDX-License-Identifier: GPL-3.0-only
// Localhost rustls image proxy: fetch with Referer, validate content-type, cap size.
// Port of RemoteVideo.kt image proxy (hongguoTV commit 101dc55). GPL-3.0-only.

use crate::error::EngineError;

const MAX_IMAGE_BYTES: usize = 5 * 1024 * 1024;
const ALLOWED: &[&str] = &[
    "image/jpeg",
    "image/png",
    "image/webp",
    "image/gif",
    "image/bmp",
    "image/x-icon",
    "image/avif",
    "image/heic",
    "image/heif",
];

pub struct Image {
    pub bytes: Vec<u8>,
    pub content_type: String,
}

/// Fetch an image through the rustls client. Rejects non-http(s), userinfo, disallowed
/// content-type, and bodies over 5 MiB.
pub async fn fetch_image(
    client: &reqwest::Client,
    raw_url: &str,
    referer: &str,
) -> Result<Image, EngineError> {
    let parsed = reqwest::Url::parse(raw_url).map_err(|e| EngineError::Http(e.to_string()))?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err(EngineError::InvalidModel("unsupported scheme".into()));
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err(EngineError::InvalidModel("userinfo not allowed".into()));
    }
    let mut req = client.get(parsed.clone());
    if !referer.is_empty() {
        req = req.header(reqwest::header::REFERER, referer);
    }
    let resp = client
        .execute(req.build().map_err(|e| EngineError::Http(e.to_string()))?)
        .await
        .map_err(|e| EngineError::Http(e.to_string()))?;
    if !resp.status().is_success() {
        return Err(EngineError::UpstreamRejected { code: resp.status().as_u16() as i32 });
    }
    let ct = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("")
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_lowercase();
    if !ALLOWED.contains(&ct.as_str()) {
        return Err(EngineError::InvalidModel("disallowed content-type".into()));
    }
    if let Some(len) = resp.content_length() {
        if len as usize > MAX_IMAGE_BYTES {
            return Err(EngineError::InvalidModel("image too large".into()));
        }
    }
    let bytes = resp
        .bytes()
        .await
        .map_err(|e| EngineError::Http(e.to_string()))?
        .to_vec();
    if bytes.len() > MAX_IMAGE_BYTES {
        return Err(EngineError::InvalidModel("image too large".into()));
    }
    Ok(Image { bytes, content_type: ct })
}