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
    #[serde(default)]
    pub avatar_url: String,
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

/// Web passport application id required by `get_qrcode`, `check_qrconnect`,
/// and `/passport/account/info/v2/`.
pub const PASSPORT_WEB_AID: &str = "803683";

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
    let next = format!("{base}/");
    let url = format!(
        "{base}/passport/web/get_qrcode/?aid={PASSPORT_WEB_AID}&next={}&account_sdk_source=web",
        urlencoding::encode(&next)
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
            .filter(|s| !s.is_empty())
            .map(str::to_string)
    };
    let token = match pick(&["token", "qrcode_token", "qr_token"]) {
        Some(token) => token,
        None => {
            let error_code = data
                .get("error_code")
                .or_else(|| value.get("error_code"))
                .and_then(|v| v.as_i64())
                .unwrap_or(0);
            if error_code != 0 {
                let description = data
                    .get("description")
                    .or_else(|| value.get("description"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                return Err(EngineError::InvalidModel(if description.is_empty() {
                    format!(
                        "qr begin payload has no token (error_code: {error_code}, keys: {})",
                        keys_of(data)
                    )
                } else {
                    format!(
                        "qr begin payload has no token (error_code: {error_code}, description: {description}, keys: {})",
                        keys_of(data)
                    )
                }));
            }
            return Err(EngineError::InvalidModel(format!(
                "qr begin payload has no token (keys: {})",
                keys_of(data)
            )));
        }
    };
    let qr_url = ["qrcode_index_url", "qrcode_url", "url", "qrcode"]
        .iter()
        .filter_map(|k| data.get(*k).and_then(|v| v.as_str()))
        .find(|s| s.starts_with("http"))
        .map(str::to_string)
        .unwrap_or_else(|| {
            let base = base.trim_end_matches('/');
            format!("{base}{QR_PAGE}?token={}", urlencoding::encode(&token))
        });
    let expires_at_ms = if let Some(expires_in) = data.get("expires_in").and_then(|v| v.as_u64()) {
        now_ms().saturating_add(expires_in.saturating_mul(1000))
    } else if let Some(expire_time) = data.get("expire_time").and_then(|v| v.as_u64()) {
        if expire_time >= 1_000_000_000 {
            expire_time.saturating_mul(1000)
        } else {
            now_ms().saturating_add(expire_time.saturating_mul(1000))
        }
    } else {
        now_ms().saturating_add(120_000)
    };
    Ok(QrSession {
        app_auth_url: format!("{}/passport/web/check_qrconnect/", base.trim_end_matches('/')),
        session_token: token,
        qr_url,
        expires_at_ms,
    })
}

/// Poll a QR session against `base`.
///
/// Both an HTTP 302 redirect carrying session cookies and an HTTP 200 JSON
/// `"confirmed"` payload (following `redirect_url` up to 5 hops) authorize the
/// login; the merged cookies become the credentials blob the cloud endpoints
/// consume. Pending, scanned, expired and rejected are read from the JSON
/// status.
pub async fn qr_poll_at(
    client: &crate::http::HttpClient,
    base: &str,
    session_token: &str,
) -> Result<QrStatus, EngineError> {
    let base = base.trim_end_matches('/');
    let next = format!("{base}/");
    let url = format!(
        "{base}/passport/web/check_qrconnect/?aid={PASSPORT_WEB_AID}&next={}&account_sdk_source=web&token={}",
        urlencoding::encode(&next),
        urlencoding::encode(session_token),
    );
    let fetch = crate::scope::RequestScope::foreground()
        .sign_and_fetch_with(client, &url, None, &[])
        .await?;
    if fetch.status == 410 {
        return Ok(QrStatus::Expired);
    }

    let mut cookies = std::collections::BTreeMap::new();
    merge_set_cookies(&mut cookies, &fetch.set_cookies);

    let json_status = extract_json_status(&fetch.text);
    let is_confirmed = matches!(json_status.as_deref(), Some("confirmed") | Some("4"));
    let redirect_url = if is_confirmed {
        extract_redirect_url(&fetch.text)
    } else {
        None
    };

    let mut next_hop = fetch.location.clone().or(redirect_url);
    let mut current_url = url;
    let mut redirected = fetch.location.is_some();

    for _ in 0..5 {
        let Some(location) = next_hop.take() else {
            break;
        };
        let resolved = resolve_redirect_url(&current_url, &location, base)?;
        let cookie_str = format_cookie_map(&cookies);
        let headers: Vec<(String, String)> = if cookie_str.is_empty() {
            Vec::new()
        } else {
            vec![("Cookie".to_string(), cookie_str)]
        };
        match crate::scope::RequestScope::foreground()
            .sign_and_fetch_with(client, &resolved, None, &headers)
            .await
        {
            Ok(hop) => {
                merge_set_cookies(&mut cookies, &hop.set_cookies);
                if hop.location.is_some() {
                    redirected = true;
                }
                current_url = resolved;
                next_hop = hop.location;
            }
            Err(err) => {
                if !cookies.is_empty() {
                    break;
                }
                return Err(err);
            }
        }
    }

    let merged_cookie_header = format_cookie_map(&cookies);
    if (redirected || is_confirmed) && !merged_cookie_header.is_empty() {
        return Ok(QrStatus::Authorized {
            credentials_json: serde_json::json!({ "cookie": merged_cookie_header }).to_string(),
        });
    }
    if is_confirmed {
        return Err(EngineError::InvalidModel(
            "qr poll confirmed without session cookies".into(),
        ));
    }

    let merged_set_cookies: Vec<String> = cookies
        .iter()
        .map(|(name, value)| format!("{name}={value}"))
        .collect();
    parse_qr_poll(&fetch.text, &merged_set_cookies, fetch.status, redirected)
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
    let token = extract_json_status_from_value(&value);
    match token.as_deref() {
        Some("0") | Some("new") => Ok(QrStatus::Pending),
        Some("1") | Some("scanned") => Ok(QrStatus::Scanned),
        Some("2") | Some("expired") | Some("5") => Ok(QrStatus::Expired),
        Some("3") | Some("rejected") | Some("refused") | Some("cancel") | Some("canceled") => {
            Ok(QrStatus::Rejected)
        }
        Some("confirmed") | Some("4") => {
            if cookies.is_empty() {
                Err(EngineError::InvalidModel(
                    "qr poll confirmed without session cookies".into(),
                ))
            } else {
                Ok(QrStatus::Authorized {
                    credentials_json: serde_json::json!({ "cookie": cookies }).to_string(),
                })
            }
        }
        None => {
            let error_code = data
                .get("error_code")
                .or_else(|| value.get("error_code"))
                .and_then(|v| v.as_i64())
                .unwrap_or(0);
            if error_code != 0 {
                let description = data
                    .get("description")
                    .or_else(|| value.get("description"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                let desc_lower = description.to_ascii_lowercase();
                if desc_lower.contains("expire")
                    || description.contains("过期")
                    || description.contains("超时")
                    || description.contains("失效")
                {
                    return Ok(QrStatus::Expired);
                }
                return Err(EngineError::InvalidModel(if description.is_empty() {
                    format!("qr poll failed (error_code: {error_code})")
                } else {
                    format!(
                        "qr poll failed (error_code: {error_code}, description: {description})"
                    )
                }));
            }
            Ok(QrStatus::Pending)
        }
        Some(other) => Err(EngineError::InvalidModel(format!(
            "unrecognised qr status {other}"
        ))),
    }
}

fn extract_json_status(body: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(body).ok()?;
    extract_json_status_from_value(&value)
}

fn extract_json_status_from_value(value: &serde_json::Value) -> Option<String> {
    let data = value.get("data").unwrap_or(value);
    data.get("status")
        .or_else(|| data.get("state"))
        .or_else(|| value.get("status"))
        .and_then(|v| {
            v.as_u64()
                .map(|n| n.to_string())
                .or_else(|| v.as_str().map(|s| s.trim().to_ascii_lowercase()))
        })
        .filter(|s| !s.is_empty())
}

fn extract_redirect_url(body: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(body).ok()?;
    let data = value.get("data").unwrap_or(&value);
    data.get("redirect_url")
        .or_else(|| value.get("redirect_url"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

fn resolve_redirect_url(current_url: &str, location: &str, base: &str) -> Result<String, EngineError> {
    let base_url = url::Url::parse(current_url)
        .or_else(|_| url::Url::parse(base))
        .map_err(|e| EngineError::InvalidModel(format!("invalid redirect base url: {e}")))?;
    base_url
        .join(location)
        .map(|u| u.to_string())
        .map_err(|e| EngineError::InvalidModel(format!("invalid redirect location {location}: {e}")))
}

fn keys_of(value: &serde_json::Value) -> String {
    value
        .as_object()
        .map(|o| o.keys().cloned().collect::<Vec<_>>().join(", "))
        .unwrap_or_else(|| "<not an object>".into())
}

fn merge_set_cookies(jar: &mut std::collections::BTreeMap<String, String>, set_cookies: &[String]) {
    for raw in set_cookies {
        let Some(pair) = raw.split(';').next().map(str::trim) else {
            continue;
        };
        let Some((name, value)) = pair.split_once('=') else {
            continue;
        };
        let name = name.trim();
        let value = value.trim();
        if name.is_empty() || value.is_empty() {
            continue;
        }
        jar.insert(name.to_string(), value.to_string());
    }
}

fn format_cookie_map(jar: &std::collections::BTreeMap<String, String>) -> String {
    jar.iter()
        .map(|(name, value)| format!("{name}={value}"))
        .collect::<Vec<_>>()
        .join("; ")
}

fn cookie_header(set_cookies: &[String]) -> String {
    let mut jar = std::collections::BTreeMap::new();
    merge_set_cookies(&mut jar, set_cookies);
    format_cookie_map(&jar)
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
        avatar_url: j.get("avatar_url").and_then(|v| v.as_str()).unwrap_or("").to_string(),
    })
}

/// Parse a `/passport/account/info/v2/` JSON body.
pub fn parse_passport_profile(body: &str) -> Result<AccountProfile, EngineError> {
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("passport profile is not JSON".into()))?;
    let data = j.get("data").unwrap_or(&j);
    let error_code = data
        .get("error_code")
        .or_else(|| j.get("error_code"))
        .and_then(|v| v.as_i64())
        .unwrap_or(0);
    if error_code != 0 {
        let description = data
            .get("description")
            .or_else(|| j.get("description"))
            .and_then(|v| v.as_str())
            .unwrap_or("");
        return Err(EngineError::InvalidModel(if description.is_empty() {
            format!("passport profile failed (error_code: {error_code})")
        } else {
            format!(
                "passport profile failed (error_code: {error_code}, description: {description})"
            )
        }));
    }
    let user_id = data
        .get("user_id_str")
        .and_then(|v| v.as_str())
        .map(str::to_string)
        .or_else(|| {
            data.get("user_id").and_then(|v| {
                v.as_str()
                    .map(str::to_string)
                    .or_else(|| v.as_u64().map(|n| n.to_string()))
            })
        })
        .unwrap_or_default();
    if user_id.is_empty() || user_id == "0" {
        return Err(EngineError::InvalidModel(
            "passport profile has no user_id".into(),
        ));
    }
    let name = data
        .get("screen_name")
        .or_else(|| data.get("name"))
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let avatar_url = data
        .get("avatar_url")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let biz_user_id = data
        .get("biz_user_id")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    Ok(AccountProfile {
        user_id,
        biz_user_id,
        name,
        avatar_url,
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
