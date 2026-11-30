// SPDX-License-Identifier: GPL-3.0-only
// Anonymous device registration over HTTP (POST /service/2/device_register/).
// Port of DeviceRegister.kt / PlaybackDeviceSession.kt register closure
// (hongguoTV commit 101dc55). GPL-3.0-only.

use super::device::{self, Registered};
use crate::error::EngineError;
use crate::http::build_http_client;
use std::collections::BTreeMap;

/// Perform one anonymous registration against a given base URL (host+path+query).
pub async fn register_at(
    client: &reqwest::Client,
    url: &str,
    dev: &BTreeMap<String, String>,
    now: i64,
    rnd: &[u8; 32],
) -> Result<Registered, EngineError> {
    let body = device::payload(dev, now, rnd);
    let mut req = client.post(url).body(body.clone());
    for (k, v) in device::headers(&body, dev, now) {
        req = req.header(k, v);
    }
    let resp = client
        .execute(req.build().map_err(|e| EngineError::Http(e.to_string()))?)
        .await
        .map_err(|e| EngineError::Http(e.to_string()))?;
    let set_cookies: Vec<String> = resp
        .headers()
        .get_all(reqwest::header::SET_COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok().map(|s| s.to_string()))
        .collect();
    let text = resp.text().await.map_err(|e| EngineError::Http(e.to_string()))?;
    device::parse(&text, &set_cookies).ok_or_else(|| EngineError::UpstreamRejected { code: 0 })
}

/// Perform one anonymous registration. `rnd` injected for deterministic tests.
pub async fn register(
    client: &reqwest::Client,
    dev: &BTreeMap<String, String>,
    now: i64,
    rnd: &[u8; 32],
) -> Result<Registered, EngineError> {
    register_at(client, &device::url(), dev, now, rnd).await
}

/// Convenience: build a default client and register with the vendor device map.
pub async fn register_default(now: i64, rnd: &[u8; 32]) -> Result<Registered, EngineError> {
    let client = build_http_client(8000)?;
    let dev: BTreeMap<String, String> = crate::crypto::vendor_device().into_iter().collect();
    register(&client, &dev, now, rnd).await
}