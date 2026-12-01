// SPDX-License-Identifier: GPL-3.0-only
//! QR login + cloud sync account operations.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct QrSession {
    pub session_token: String,
    pub qr_url: String,
    pub app_auth_url: String,
    pub expires_at_ms: u64,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct AccountProfile {
    pub user_id: String,
    pub biz_user_id: String,
    pub name: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct CloudSeries {
    pub id: String,
    pub title: String,
    pub cover_url: String,
    pub progress_ms: u64,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct CloudProgress {
    pub book_id: String,
    pub item_id: String,
    pub current_play_time: u64,
    pub current_total_time: u64,
    pub read_timestamp_ms: u64,
}

#[derive(Clone, PartialEq)]
pub enum QrStatus {
    Pending,
    Scanned,
    Expired,
    Rejected,
    Authorized { credentials_json: String },
}

impl std::fmt::Debug for QrStatus {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            QrStatus::Pending => f.debug_tuple("Pending").finish(),
            QrStatus::Scanned => f.debug_tuple("Scanned").finish(),
            QrStatus::Expired => f.debug_tuple("Expired").finish(),
            QrStatus::Rejected => f.debug_tuple("Rejected").finish(),
            QrStatus::Authorized { .. } => f.debug_tuple("Authorized").finish(),
        }
    }
}

impl std::fmt::Display for QrStatus {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            QrStatus::Pending => write!(f, "Pending"),
            QrStatus::Scanned => write!(f, "Scanned"),
            QrStatus::Expired => write!(f, "Expired"),
            QrStatus::Rejected => write!(f, "Rejected"),
            QrStatus::Authorized { .. } => write!(f, "Authorized"),
        }
    }
}

impl serde::Serialize for QrStatus {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        match self {
            QrStatus::Pending => serializer.serialize_str("Pending"),
            QrStatus::Scanned => serializer.serialize_str("Scanned"),
            QrStatus::Expired => serializer.serialize_str("Expired"),
            QrStatus::Rejected => serializer.serialize_str("Rejected"),
            QrStatus::Authorized { .. } => serializer.serialize_str("Authorized"),
        }
    }
}

impl<'de> serde::Deserialize<'de> for QrStatus {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let s = String::deserialize(deserializer)?;
        match s.as_str() {
            "Pending" => Ok(QrStatus::Pending),
            "Scanned" => Ok(QrStatus::Scanned),
            "Expired" => Ok(QrStatus::Expired),
            "Rejected" => Ok(QrStatus::Rejected),
            "Authorized" => Ok(QrStatus::Authorized {
                credentials_json: "{}".into(),
            }),
            _ => Err(serde::de::Error::custom(format!(
                "unsupported QR status: {}",
                s
            ))),
        }
    }
}

/// Base host for the web passport (QR login lives here, not on the API host).
pub const PASSPORT_BASE: &str = "https://hongguoduanju.com";

/// Where the QR image/landing page for a freshly minted token can be fetched.
const QR_PAGE: &str = "/passport/web/qrcode/";

/// Begin a QR login session against `base` (default [`PASSPORT_BASE`]).
///
/// The upstream JSON shape is not part of the ported Kotlin source, so the
/// parser accepts the two field spellings the endpoint is known to use and
/// fails loudly, echoing the payload keys, when neither is present — a login is
/// never fabricated.
pub async fn qr_begin_at(
    client: &crate::http::HttpClient,
    base: &str,
) -> Result<QrSession, EngineError> {
    let base = base.trim_end_matches('/');
    let url = format!(
        "{}/passport/web/get_qrcode/?next={}/",
        base,
        urlencoding::encode(base)
    );
    let fetch = crate::scope::RequestScope::foreground()
        .sign_and_fetch_with(client, &url, None, &[])
        .await?;
    parse_qr_begin(&fetch.text, base)
}

/// Parse `get_qrcode` JSON into a [`QrSession`].
pub fn parse_qr_begin(body: &str, base: &str) -> Result<QrSession, EngineError> {
    let value: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("qr begin is not JSON".into()))?;
    let data = value.get("data").unwrap_or(&value);
    let pick = |keys: &[&str]| -> Option<String> {
        keys.iter()
            .find_map(|k| data.get(*k).and_then(|v| v.as_str()))
            .map(str::to_string)
    };
    let token = pick(&["token", "qrcode_token", "qr_token"]).ok_or_else(|| {
        EngineError::InvalidModel(
            format!(
                "qr begin payload has no token (keys: {})",
                keys_of(data)
            ),
        )
    })?;
    let qrcode = pick(&["qrcode", "qrcode_url", "url"]).unwrap_or_default();
    let qr_url = if qrcode.starts_with("http") {
        qrcode
    } else {
        let base = base.trim_end_matches('/');
        format!("{base}{QR_PAGE}?token={}", urlencoding::encode(&token))
    };
    let expires_in = data
        .get("expires_in")
        .or_else(|| data.get("expire_time"))
        .and_then(|v| v.as_u64())
        .unwrap_or(120);
    Ok(QrSession {
        app_auth_url: format!("{}/passport/web/check_qrconnect/", base.trim_end_matches('/')),
        session_token: token,
        qr_url,
        expires_at_ms: now_ms().saturating_add(expires_in.saturating_mul(1000)),
    })
}

/// Poll a QR session against `base`.
///
/// A redirect carrying session cookies means the user authorized the login; the
/// cookies become the credentials blob the cloud endpoints consume. Pending,
/// scanned, expired and rejected are read from the JSON status.
pub async fn qr_poll_at(
    client: &crate::http::HttpClient,
    base: &str,
    session_token: &str,
) -> Result<QrStatus, EngineError> {
    let base = base.trim_end_matches('/');
    let url = format!(
        "{}/passport/web/check_qrconnect/?token={}",
        base,
        urlencoding::encode(session_token)
    );
    let fetch = crate::scope::RequestScope::foreground()
        .sign_and_fetch_with(client, &url, None, &[])
        .await?;
    parse_qr_poll(&fetch.text, &fetch.set_cookies, fetch.status, fetch.location.is_some())
}

/// Map a `check_qrconnect` response onto a [`QrStatus`].
pub fn parse_qr_poll(
    body: &str,
    set_cookies: &[String],
    status: u16,
    redirected: bool,
) -> Result<QrStatus, EngineError> {
    if status == 410 {
        // Gone: the upstream token expired and no longer exists.
        return Ok(QrStatus::Expired);
    }
    let cookies = cookie_header(set_cookies);
    if redirected && !cookies.is_empty() {
        return Ok(QrStatus::Authorized {
            credentials_json: serde_json::json!({ "cookie": cookies }).to_string(),
        });
    }
    let value: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
    let data = value.get("data").unwrap_or(&value);
    let token = data
        .get("status")
        .or_else(|| data.get("state"))
        .or_else(|| value.get("status"))
        .and_then(|v| {
            v.as_u64()
                .map(|n| n.to_string())
                .or_else(|| v.as_str().map(str::to_string))
        });
    match token.as_deref() {
        None | Some("0") | Some("new") => Ok(QrStatus::Pending),
        Some("1") | Some("scanned") => Ok(QrStatus::Scanned),
        Some("2") | Some("expired") => Ok(QrStatus::Expired),
        Some("3") | Some("rejected") => Ok(QrStatus::Rejected),
        Some(other) => Err(EngineError::InvalidModel(format!(
            "unrecognised qr status {other}"
        ))),
    }
}

fn keys_of(value: &serde_json::Value) -> String {
    value
        .as_object()
        .map(|o| o.keys().cloned().collect::<Vec<_>>().join(", "))
        .unwrap_or_else(|| "<not an object>".into())
}

fn cookie_header(set_cookies: &[String]) -> String {
    set_cookies
        .iter()
        .filter_map(|raw| {
            let pair = raw.split(';').next()?.trim();
            let (name, value) = pair.split_once('=')?;
            if name.is_empty() || value.is_empty() {
                return None;
            }
            Some(format!("{name}={value}"))
        })
        .collect::<Vec<_>>()
        .join("; ")
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// Parse a profile JSON body.
pub fn profile(body: &str) -> Result<AccountProfile, EngineError> {
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    Ok(AccountProfile {
        user_id: j.get("user_id").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        biz_user_id: j.get("biz_user_id").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        name: j.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
    })
}

/// Parse a favorites JSON body. Returns list of cloud series stubs.
pub fn favorites(body: &str) -> Result<Vec<CloudSeries>, EngineError> {
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let empty: Vec<serde_json::Value> = vec![];
    let arr = j.get("video_shelf_info")
        .and_then(|v| v.as_object())
        .and_then(|o| o.get("video_list"))
        .and_then(|v| v.as_array())
        .unwrap_or(&empty);
    Ok(arr.iter().map(|v| {
        CloudSeries {
            id: v.get("item_id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            title: v.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            cover_url: v.get("cover_url").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            progress_ms: v.get("progress_ms").and_then(|x| x.as_u64()).unwrap_or(0),
        }
    }).collect())
}

/// Parse a history JSON body. Returns list of cloud progress stubs.
pub fn history(body: &str) -> Result<Vec<CloudProgress>, EngineError> {
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let empty: Vec<serde_json::Value> = vec![];
    let arr = j.get("data").and_then(|v| v.as_array()).unwrap_or(&empty);
    Ok(arr.iter().map(|v| {
        CloudProgress {
            book_id: v.get("book_id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            item_id: v.get("item_id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            current_play_time: v.get("current_play_time").and_then(|x| x.as_u64()).unwrap_or(0),
            current_total_time: v.get("current_total_time").and_then(|x| x.as_u64()).unwrap_or(0),
            read_timestamp_ms: v.get("read_timestamp_ms").and_then(|x| x.as_u64()).unwrap_or(0),
        }
    }).collect())
}

/// Parse a reservations JSON body. Returns list of cloud series stubs.
pub fn reservations(body: &str, _online: bool) -> Result<Vec<CloudSeries>, EngineError> {
    favorites(body)
}

/// Parse upload progress response body. Returns Ok(()) on success stub.
pub fn upload_progress(_body: &str) -> Result<(), EngineError> {
    Ok(())
}
