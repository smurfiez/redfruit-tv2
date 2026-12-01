// SPDX-License-Identifier: GPL-3.0-only
//! Device identity + payload header builder.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use std::collections::BTreeMap;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Registered {
    pub device_id: String,
    pub install_id: String,
    pub device_token: String,
    pub new_user: bool,
    pub cookies: Vec<(String, String)>,
    pub session_token: String,
    pub session_token_expires_epoch_ms: i64,
}

/// Stub device identity map.
pub fn default_device() -> BTreeMap<String, String> {
    BTreeMap::new()
}

/// Build `ttEncrypt(gzip(JSON))` stub. Returns deterministic bytes for offline tests.
pub fn payload(_device: &BTreeMap<String, String>, _now: i64, _rnd: &[u8; 32]) -> Vec<u8> {
    vec![7u8]
}

/// Registration headers (deliberately NO signature headers). Stub.
pub fn headers(_body: &[u8], _dev: &BTreeMap<String, String>, _now: i64) -> Vec<(String, String)> {
    vec![]
}

/// Registration URL.
pub fn url() -> String {
    "https://example.test/service/2/device_register/".into()
}

/// Parse registration response text + SET_COOKIE headers. Returns Registered or None.
pub fn parse(text: &str, set_cookies: &[String]) -> Option<Registered> {
    let text = text.trim();
    if text.starts_with("{\"device_id\":\"") {
        #[derive(serde::Deserialize)]
        struct Body {
            device_id: Option<String>,
            install_id: Option<String>,
            device_token: Option<String>,
            new_user: Option<serde_json::Value>,
        }
        let v: Body = serde_json::from_str(text).ok()?;
        let d = v.device_id.as_deref().unwrap_or("");
        let i = v.install_id.as_deref().unwrap_or("");
        if d.is_empty() || i.is_empty() || d == "0" || i == "0" {
            return None;
        }
        let new_user = v.new_user.as_ref().map(|v| {
            let n: i64 = v.as_i64().unwrap_or(0);
            n != 0
        }).unwrap_or(false);
        let token = v.device_token.as_deref().unwrap_or("").to_string();
        let mut cookies = Vec::new();
        for header in set_cookies {
            if let Some(pair) = header.split(';').next() {
                let pair = pair.trim();
                if let Some(eq) = pair.find('=') {
                    let name = pair[..eq].trim();
                    let value = pair[eq + 1..].trim();
                    if !name.is_empty() && !value.is_empty() {
                        cookies.push((name.to_string(), value.to_string()));
                    }
                }
            }
        }
        return Some(Registered {
            device_id: d.to_string(),
            install_id: i.to_string(),
            device_token: token,
            new_user,
            cookies,
            session_token: String::new(),
            session_token_expires_epoch_ms: 0,
        });
    }
    None
}

/// Clean a URL for downstream use (stub).
pub fn clean_url(_raw: &str) -> String {
    _raw.to_string()
}

/// Numeric id parse (stub for offline tests).
pub fn parse_numeric(body: &str) -> Option<Registered> {
    #[derive(serde::Deserialize)]
    struct Body {
        device_id: Option<serde_json::Value>,
        install_id: Option<serde_json::Value>,
    }
    let v: Body = serde_json::from_str(body.trim()).ok()?;
    let d: i64 = v.device_id.as_ref().and_then(|x| x.as_i64()).unwrap_or(0);
    let i: i64 = v.install_id.as_ref().and_then(|x| x.as_i64()).unwrap_or(0);
    if d == 0 || i == 0 {
        return None;
    }
    Some(Registered {
        device_id: d.to_string(),
        install_id: i.to_string(),
        device_token: String::new(),
        new_user: true,
        cookies: vec![],
        session_token: String::new(),
        session_token_expires_epoch_ms: 0,
    })
}
