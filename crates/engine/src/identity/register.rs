// SPDX-License-Identifier: GPL-3.0-only
// Anonymous device registration over HTTP (`POST /service/2/device_register/`).
// Port of DeviceRegister.kt (/payload /headers /parse) and the registration
// closure of PlaybackDeviceSession.kt (hongguoTV commit 101dc55).
// GPL-3.0-only.

use super::device::{self, DeviceIdentity, Registered};
use crate::error::EngineError;
use crate::http::HttpClient;
use std::collections::BTreeMap;

/// One registration outcome: the identity to persist plus the raw vendor reply
/// (its `Set-Cookie` values feed the session cookie string).
#[derive(Clone, Debug)]
pub struct Registration {
    pub identity: DeviceIdentity,
    pub registered: Registered,
}

/// Perform one anonymous registration against a given endpoint URL.
pub async fn register_at(
    client: &reqwest::Client,
    url: &str,
    dev: &BTreeMap<String, String>,
    now: i64,
    rnd: &[u8; 32],
) -> Result<Registered, EngineError> {
    let body = device::payload(dev, now, rnd);
    let mut request = client.post(url).body(body.clone());
    for (name, value) in device::headers(&body, dev, now) {
        request = request.header(name, value);
    }
    let response = client
        .execute(
            request
                .build()
                .map_err(|e| EngineError::Http(e.to_string()))?,
        )
        .await
        .map_err(|e| transport_error(&e))?;

    let status = response.status();
    if !status.is_success() {
        return Err(EngineError::UpstreamRejected {
            code: i32::from(status.as_u16()),
        });
    }
    let set_cookies: Vec<String> = response
        .headers()
        .get_all(reqwest::header::SET_COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok().map(|s| s.to_string()))
        .collect();
    let text = response.text().await.map_err(|e| transport_error(&e))?;
    if text.trim().is_empty() {
        // `EmptyPlaybackResponseException("stage=register")` upstream.
        return Err(EngineError::EmptyResponse);
    }
    device::parse(&text, &set_cookies).ok_or(EngineError::UpstreamRejected { code: 0 })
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
    let client = crate::http::build_http_client(crate::http::REQUEST_TIMEOUT_MS)?;
    register(&client, &device::default_device(), now, rnd).await
}

/// Register a brand-new anonymous identity using a random seed.
///
/// This is the cold-start path: no stored identity exists yet, so `cdid` and
/// `openudid` are minted from the fresh seed and the vendor assigns the
/// `device_id` / `install_id` pair. The caller persists the returned identity.
pub async fn register_new() -> Result<Registration, EngineError> {
    let client = crate::http::build_http_client(crate::http::REQUEST_TIMEOUT_MS)?;
    register_new_with(&client).await
}

/// [`register_new_with`] against an explicit endpoint URL, so a test/proxy can
/// redirect anonymous registration to a local server via `REDFRUIT_DEVICE_BASE`.
pub async fn register_new_with_at(
    client: &HttpClient,
    url: &str,
) -> Result<Registration, EngineError> {
    let mut rnd = [0u8; 32];
    {
        use rand::RngCore;
        rand::thread_rng().fill_bytes(&mut rnd);
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    register_identity_at(client, url, &device::default_device(), now, &rnd).await
}

/// [`register_new`] against an already-built client (keeps one pool per app).
pub async fn register_new_with(client: &HttpClient) -> Result<Registration, EngineError> {
    register_new_with_at(client, &device::url()).await
}

/// Register and return the persistable [`DeviceIdentity`].
///
/// `cdid` / `openudid` are minted from `rnd` when the device map has none, so the
/// value the payload sends is exactly the value persisted here
/// (`DeviceRegistrar.newDevInfo`).
pub async fn register_identity_at(
    client: &HttpClient,
    url: &str,
    dev: &BTreeMap<String, String>,
    now_ms: i64,
    rnd: &[u8; 32],
) -> Result<Registration, EngineError> {
    let mut dev = dev.clone();
    if !dev.contains_key("cdid") {
        dev.insert("cdid".into(), device::derive_uuid(rnd, "cdid"));
    }
    if !dev.contains_key("openudid") {
        dev.insert("openudid".into(), device::derive_openudid(rnd));
    }
    let registered = register_at(client, url, &dev, now_ms, rnd).await?;
    let identity = DeviceIdentity {
        device_id: registered.device_id.clone(),
        install_id: registered.install_id.clone(),
        cdid: dev.get("cdid").cloned().unwrap_or_default(),
        // The registration reply carries no secret key; `registerKey` is the
        // optional second call in DeviceRegistrar.kt and stays unset here.
        secret_key: String::new(),
        openudid: dev.get("openudid").cloned().unwrap_or_default(),
        created_at_ms: now_ms.max(0) as u64,
    };
    Ok(Registration {
        identity,
        registered,
    })
}

/// Classify a reqwest transport failure without leaking request details.
fn transport_error(error: &reqwest::Error) -> EngineError {
    if error.is_timeout() {
        EngineError::RequestTimeout("device_register".into())
    } else if error.is_connect() {
        EngineError::TransientNetwork(error.to_string())
    } else {
        EngineError::Http(error.to_string())
    }
}
