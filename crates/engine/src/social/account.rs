// SPDX-License-Identifier: GPL-3.0-only
//! QR login + cloud sync account operations.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::catalog::clean_url;
use crate::error::EngineError;

#[derive(Clone, serde::Serialize, serde::Deserialize)]
pub struct QrSession {
    pub session_token: String,
    pub qr_url: String,
    pub app_auth_url: String,
    pub expires_at_ms: u64,
}

impl std::fmt::Debug for QrSession {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("QrSession")
            .field("session_token", &"[redacted]")
            .field("qr_url", &"[redacted]")
            .field("expires_at_ms", &self.expires_at_ms)
            .finish_non_exhaustive()
    }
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
    #[serde(default)]
    pub vid_index: u32,
    pub current_play_time: u64,
    pub current_total_time: u64,
    pub read_timestamp_ms: u64,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub cover_url: String,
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
pub const PASSPORT_WEB_AID: &str = "513755";

/// Where the QR image/landing page for a freshly minted token can be fetched.
const QR_PAGE: &str = "/passport/web/qrcode/";
const PASSPORT_JSSDK_VERSION: &str = "3.4.10";
const PASSPORT_JSSDK_TYPE: &str = "normal";
const PASSPORT_USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const MAX_QR_REDIRECTS: usize = 5;

/// Stateful web-passport login. The cookie jar and token stay together for the
/// whole QR flow; its `Debug` output deliberately excludes every secret value.
pub struct QrLogin {
    token: String,
    csrf: Option<String>,
    cookies: std::collections::BTreeMap<String, String>,
    expires_at_ms: u64,
    base: String,
    qr_url: String,
}

impl std::fmt::Debug for QrLogin {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("QrLogin")
            .field("base", &self.base)
            .field("expires_at_ms", &self.expires_at_ms)
            .field("has_csrf", &self.csrf.is_some())
            .field("cookie_names", &self.cookies.keys().collect::<Vec<_>>())
            .finish_non_exhaustive()
    }
}

impl QrLogin {
    /// Mint a QR session and retain its passport cookies for subsequent polls.
    pub async fn begin(client: &crate::http::HttpClient, base: &str) -> Result<Self, EngineError> {
        let base = base.trim_end_matches('/');
        let url = passport_url(base, "/passport/web/get_qrcode/", None);
        let fetch = crate::scope::RequestScope::foreground()
            .sign_and_fetch_with(client, &url, None, &browser_headers(base))
            .await?;
        let session = parse_qr_begin(&fetch.text, base)?;
        let mut login = Self {
            token: session.session_token,
            csrf: None,
            cookies: std::collections::BTreeMap::new(),
            expires_at_ms: session.expires_at_ms,
            base: base.to_string(),
            qr_url: session.qr_url,
        };
        login.merge_cookies(&fetch.set_cookies);
        Ok(login)
    }

    /// Public session data for the FFI/UI layer. The token remains available as
    /// a field on [`QrSession`], but neither it nor the QR URL appears in debug output.
    pub fn session(&self) -> QrSession {
        QrSession {
            session_token: self.token.clone(),
            qr_url: self.qr_url.clone(),
            app_auth_url: format!("{}/passport/web/check_qrconnect/", self.base),
            expires_at_ms: self.expires_at_ms,
        }
    }

    /// Token used by the caller to reject polls for an older QR session.
    pub fn session_token(&self) -> &str {
        &self.token
    }

    /// Poll once, following a confirmed login through at most five same-origin
    /// redirects and merging cookies from every response.
    pub async fn poll(
        &mut self,
        client: &crate::http::HttpClient,
    ) -> Result<QrStatus, EngineError> {
        self.poll_inner(client)
            .await
            .map_err(|error| self.redact_error(error))
    }

    async fn poll_inner(
        &mut self,
        client: &crate::http::HttpClient,
    ) -> Result<QrStatus, EngineError> {
        if self.expires_at_ms != 0 && now_ms() >= self.expires_at_ms {
            return Ok(QrStatus::Expired);
        }

        let url = passport_url(
            &self.base,
            "/passport/web/check_qrconnect/",
            Some(&self.token),
        );
        let mut headers = browser_headers(&self.base);
        let cookie = format_cookie_map(&self.cookies);
        if !cookie.is_empty() {
            headers.push(("Cookie".to_string(), cookie));
        }
        if let Some(csrf) = &self.csrf {
            headers.push(("x-tt-passport-csrf-token".to_string(), csrf.clone()));
        }
        let fetch = match crate::scope::RequestScope::foreground()
            .sign_and_fetch_with(client, &url, None, &headers)
            .await
        {
            Ok(fetch) => fetch,
            Err(EngineError::UpstreamRejected { code: 410 }) => return Ok(QrStatus::Expired),
            Err(error) => return Err(error),
        };
        if fetch.status == 410 {
            return Ok(QrStatus::Expired);
        }
        self.merge_cookies(&fetch.set_cookies);

        let json_status = extract_json_status(&fetch.text);
        let is_confirmed = matches!(
            json_status.as_deref(),
            Some("3") | Some("confirmed") | Some("4")
        );
        let is_redirect = (300..400).contains(&fetch.status);
        if !is_confirmed && !is_redirect {
            return parse_qr_poll(&fetch.text, &[], fetch.status, false);
        }

        let mut next_hop = fetch.location.clone().or_else(|| {
            if is_confirmed {
                extract_redirect_url(&fetch.text)
            } else {
                None
            }
        });
        let mut current_url = url;
        let mut hops = 0;
        while let Some(location) = next_hop.take() {
            if hops == MAX_QR_REDIRECTS {
                return Err(EngineError::InvalidModel(
                    "qr poll exceeded the redirect limit".into(),
                ));
            }
            let resolved = resolve_redirect_url(&current_url, &location, &self.base)?;
            let cookie = format_cookie_map(&self.cookies);
            let mut headers = browser_headers(&self.base);
            if !cookie.is_empty() {
                headers.push(("Cookie".to_string(), cookie));
            }
            let hop = crate::scope::RequestScope::foreground()
                .sign_and_fetch_with(client, &resolved, None, &headers)
                .await?;
            self.merge_cookies(&hop.set_cookies);
            current_url = resolved;
            next_hop = hop.location;
            hops += 1;
        }

        if has_session_cookie(&self.cookies) {
            Ok(QrStatus::Authorized {
                credentials_json: credentials_json(&self.cookies),
            })
        } else if is_confirmed {
            Err(EngineError::InvalidModel(
                "qr poll confirmed without session cookies".into(),
            ))
        } else {
            Err(EngineError::InvalidModel(
                "qr poll redirect completed without session cookies".into(),
            ))
        }
    }

    fn merge_cookies(&mut self, set_cookies: &[String]) {
        merge_set_cookies(&mut self.cookies, set_cookies);
        self.csrf = self.cookies.get("passport_csrf_token").cloned();
    }

    fn redact_error(&self, error: EngineError) -> EngineError {
        let mut secrets = vec![self.token.as_str()];
        if let Some(csrf) = &self.csrf {
            secrets.push(csrf);
        }
        secrets.extend(self.cookies.values().map(String::as_str));
        redact_engine_error(error, &secrets)
    }
}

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
    QrLogin::begin(client, base)
        .await
        .map(|login| login.session())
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
        app_auth_url: format!(
            "{}/passport/web/check_qrconnect/",
            base.trim_end_matches('/')
        ),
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
    let mut login = QrLogin {
        token: session_token.to_string(),
        csrf: None,
        cookies: std::collections::BTreeMap::new(),
        expires_at_ms: 0,
        base: base.trim_end_matches('/').to_string(),
        qr_url: String::new(),
    };
    login.poll(client).await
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
    let mut cookies = std::collections::BTreeMap::new();
    merge_set_cookies(&mut cookies, set_cookies);
    if redirected {
        return if has_session_cookie(&cookies) {
            Ok(QrStatus::Authorized {
                credentials_json: credentials_json(&cookies),
            })
        } else {
            Err(EngineError::InvalidModel(
                "qr poll redirect completed without session cookies".into(),
            ))
        };
    }
    let value: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
    let data = value.get("data").unwrap_or(&value);
    let token = extract_json_status_from_value(&value);
    match token.as_deref() {
        Some("0") | Some("new") => Ok(QrStatus::Pending),
        Some("1") | Some("scanned") => Ok(QrStatus::Scanned),
        Some("2") | Some("expired") | Some("5") => Ok(QrStatus::Expired),
        Some("rejected") | Some("refused") | Some("cancel") | Some("canceled") => {
            Ok(QrStatus::Rejected)
        }
        Some("3") | Some("confirmed") | Some("4") => {
            if has_session_cookie(&cookies) {
                Ok(QrStatus::Authorized {
                    credentials_json: credentials_json(&cookies),
                })
            } else {
                Err(EngineError::InvalidModel(
                    "qr poll confirmed without session cookies".into(),
                ))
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
                    format!("qr poll failed (error_code: {error_code}, description: {description})")
                }));
            }
            Ok(QrStatus::Pending)
        }
        Some(other) => Err(EngineError::InvalidModel(format!(
            "unrecognised qr status {other}"
        ))),
    }
}

fn passport_url(base: &str, path: &str, token: Option<&str>) -> String {
    let next = format!("{base}/");
    let mut url = format!(
        "{base}{path}?aid={PASSPORT_WEB_AID}&passport_jssdk_version={PASSPORT_JSSDK_VERSION}&passport_jssdk_type={PASSPORT_JSSDK_TYPE}&account_sdk_source=web&is_from_ttaccountsdk=1&language=zh&next={}",
        urlencoding::encode(&next)
    );
    if let Some(token) = token {
        url.push_str("&token=");
        url.push_str(&urlencoding::encode(token));
    }
    url
}

fn browser_headers(base: &str) -> Vec<(String, String)> {
    vec![
        ("User-Agent".to_string(), PASSPORT_USER_AGENT.to_string()),
        ("Referer".to_string(), format!("{base}/")),
        ("Origin".to_string(), base.to_string()),
        (
            "Accept".to_string(),
            "application/json, text/javascript".to_string(),
        ),
    ]
}

fn has_session_cookie(cookies: &std::collections::BTreeMap<String, String>) -> bool {
    cookies.contains_key("sessionid") || cookies.contains_key("sessionid_ss")
}

fn credentials_json(cookies: &std::collections::BTreeMap<String, String>) -> String {
    serde_json::json!({ "cookie": format_cookie_map(cookies) }).to_string()
}

fn redact_engine_error(error: EngineError, secrets: &[&str]) -> EngineError {
    fn redact(text: String, secrets: &[&str]) -> String {
        let mut text = text;
        for secret in secrets.iter().filter(|secret| !secret.is_empty()) {
            text = text.replace(secret, "[redacted]");
            let encoded = urlencoding::encode(secret);
            if encoded != *secret {
                text = text.replace(encoded.as_ref(), "[redacted]");
            }
        }
        text
    }

    match error {
        EngineError::Http(text) => EngineError::Http(redact(text, secrets)),
        EngineError::TransientNetwork(text) => EngineError::TransientNetwork(redact(text, secrets)),
        EngineError::RequestTimeout(text) => EngineError::RequestTimeout(redact(text, secrets)),
        EngineError::InvalidModel(text) => EngineError::InvalidModel(redact(text, secrets)),
        EngineError::Crypto(text) => EngineError::Crypto(redact(text, secrets)),
        EngineError::BuildClient(text) => EngineError::BuildClient(redact(text, secrets)),
        other => other,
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

fn resolve_redirect_url(
    current_url: &str,
    location: &str,
    base: &str,
) -> Result<String, EngineError> {
    let current = url::Url::parse(current_url)
        .map_err(|e| EngineError::InvalidModel(format!("invalid redirect base url: {e}")))?;
    let allowed = url::Url::parse(base)
        .map_err(|e| EngineError::InvalidModel(format!("invalid passport base url: {e}")))?;
    let resolved = current
        .join(location)
        .map_err(|e| EngineError::InvalidModel(format!("invalid redirect location: {e}")))?;
    let same_origin = resolved.scheme() == allowed.scheme()
        && resolved.host_str() == allowed.host_str()
        && resolved.port_or_known_default() == allowed.port_or_known_default();
    if !same_origin || !matches!(resolved.scheme(), "http" | "https") {
        return Err(EngineError::InvalidModel(
            "qr redirect left the passport origin".into(),
        ));
    }
    Ok(resolved.to_string())
}

fn keys_of(value: &serde_json::Value) -> String {
    value
        .as_object()
        .map(|o| o.keys().cloned().collect::<Vec<_>>().join(", "))
        .unwrap_or_else(|| "<not an object>".into())
}

fn merge_set_cookies(jar: &mut std::collections::BTreeMap<String, String>, set_cookies: &[String]) {
    for raw in set_cookies {
        let mut parts = raw.split(';');
        let Some((name, value)) = parts.next().unwrap_or("").trim().split_once('=') else {
            continue;
        };
        let name = name.trim();
        let value = value.trim();
        if name.is_empty() {
            continue;
        }
        let expired = value.is_empty()
            || parts.any(|attribute| {
                attribute
                    .trim()
                    .split_once('=')
                    .is_some_and(|(key, value)| {
                        key.trim().eq_ignore_ascii_case("max-age")
                            && value.trim().parse::<i64>().is_ok_and(|age| age <= 0)
                    })
            });
        if expired {
            jar.remove(name);
        } else {
            jar.insert(name.to_string(), value.to_string());
        }
    }
}

fn format_cookie_map(jar: &std::collections::BTreeMap<String, String>) -> String {
    jar.iter()
        .map(|(name, value)| format!("{name}={value}"))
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
    let j: serde_json::Value =
        serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let data = j.get("data").unwrap_or(&j);
    Ok(AccountProfile {
        user_id: string_of(data, &["user_id", "user_id_str"]),
        biz_user_id: string_of(data, &["biz_user_id"]),
        name: pick_string(&[data, &j], &["user_name", "screen_name", "name", "nickname"]),
        avatar_url: clean_url(&pick_string(&[data, &j], &["avatar_url", "avatar"])),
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
    let j: serde_json::Value =
        serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    check_cloud_code(&j)?;
    let rows = find_rows(
        &j,
        &[
            &["data", "video_shelf_info"],
            &["data", "video_shelf_info", "video_list"],
            &["data", "bookshelf_list"],
            &["data", "video_list"],
            &["data", "list"],
            // The legacy flat spellings stay last so older fixtures keep parsing.
            &["video_shelf_info", "video_list"],
            &["video_shelf_info"],
        ],
    );
    Ok(rows.iter().filter_map(|row| favorite_series(row)).collect())
}

/// One favorites/bookshelf row → cloud series; rows without a usable id are skipped.
///
/// Ids live on the row itself, display fields often live on the nested
/// `video_data` / `book_info` object; every field falls back across both levels.
fn favorite_series(row: &serde_json::Value) -> Option<CloudSeries> {
    let obj = unwrap_row(row);
    let id = string_of(row, &["book_id", "series_id", "item_id", "id"]);
    let id = if id.is_empty() {
        string_of(obj, &["book_id", "series_id", "item_id", "id"])
    } else {
        id
    };
    if id.is_empty() {
        return None;
    }
    Some(CloudSeries {
        id,
        title: pick_string(
            &[obj, row],
            &["book_name", "series_name", "series_title", "title"],
        ),
        cover_url: clean_url(&pick_string(
            &[obj, row],
            &[
                "series_cover_url",
                "thumb_url",
                "bookshelf_thumb_url",
                "series_cover",
                "cover_url",
                "cover",
            ],
        )),
        progress_ms: {
            let collect_time = pick_u64(&[obj, row], &["collect_time"]);
            if collect_time > 0 {
                normalize_timestamp(collect_time)
            } else {
                pick_u64(&[obj, row], &["progress_ms", "current_play_time"])
            }
        },
    })
}

/// Parse a history JSON body. Returns list of cloud progress stubs.
pub fn history(body: &str) -> Result<Vec<CloudProgress>, EngineError> {
    let j: serde_json::Value =
        serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    check_cloud_code(&j)?;
    let rows = find_rows(
        &j,
        &[
            // The live device returns `{"code":0,"video_data":[…]}`; the web
            // builds wrap it once or twice under `data`.
            &["video_data"],
            &["data", "video_data"],
            &["data", "data", "video_data"],
            &["data", "list"],
            &["data", "progress_list"],
            &["data", "read_progress_list"],
            &["data", "video_list"],
            // The legacy `data`-is-the-array spelling stays last so older
            // fixtures keep parsing.
            &["data"],
        ],
    );
    Ok(rows
        .iter()
        .filter_map(|row| history_progress(row))
        .collect())
}

/// One history/progress row → cloud progress; rows without a book id are skipped.
///
/// Like [`favorite_series`], ids live on the row and the rest may live on the
/// nested `video_data` / `book_info` object; fields fall back across both.
fn history_progress(row: &serde_json::Value) -> Option<CloudProgress> {
    let obj = unwrap_row(row);
    let book_id = string_of(row, &["book_id", "series_id"]);
    let book_id = if book_id.is_empty() {
        string_of(obj, &["book_id", "series_id"])
    } else {
        book_id
    };
    if book_id.is_empty() {
        return None;
    }
    Some(CloudProgress {
        book_id,
        item_id: pick_string(&[obj, row], &["item_id", "video_id", "vid"]),
        vid_index: pick_u64(&[obj, row], &["vid_index", "episode_index"]).min(u32::MAX as u64)
            as u32,
        current_play_time: pick_u64(&[obj, row], &["current_play_time", "progress_ms"]),
        current_total_time: pick_u64(
            &[obj, row],
            &["current_total_time", "total_time", "duration_ms"],
        ),
        read_timestamp_ms: normalize_timestamp(pick_u64(
            &[obj, row],
            &["read_timestamp_ms", "read_time", "last_watch_time", "update_time"],
        )),
        title: pick_string(
            &[obj, row],
            &["book_name", "series_name", "series_title", "title"],
        ),
        cover_url: clean_url(&pick_string(
            &[obj, row],
            &["thumb_url", "series_cover_url", "series_cover", "cover_url", "cover"],
        )),
    })
}

/// Parse a reservations JSON body. Returns list of cloud series stubs.
///
/// When a row carries an online/upcoming status field (`is_online`,
/// `online_status`, `upcoming`), only rows whose flag matches `online` are kept;
/// rows without the field are always kept (the list itself decides).
pub fn reservations(body: &str, online: bool) -> Result<Vec<CloudSeries>, EngineError> {
    let j: serde_json::Value =
        serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    check_cloud_code(&j)?;
    let rows = find_rows(
        &j,
        &[
            &["data", "subscribe_items"],
            &["data", "subscribe_list"],
            &["data", "list"],
            &["data", "video_shelf_info", "video_list"],
            // The legacy flat spelling stays last so older fixtures keep parsing.
            &["video_shelf_info", "video_list"],
        ],
    );
    Ok(rows
        .iter()
        .filter(|row| match online_flag(row) {
            Some(flag) => flag == online,
            None => true,
        })
        .filter_map(|row| reservation_series(row))
        .collect())
}

/// Parse an upload-progress response; a non-zero `code` is a failure.
pub fn upload_progress(body: &str) -> Result<(), EngineError> {
    let j: serde_json::Value =
        serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    check_cloud_code(&j)
}

/// `code` / `err_no` / `error_code` present and non-zero is an upstream rejection.
fn check_cloud_code(j: &serde_json::Value) -> Result<(), EngineError> {
    for key in ["code", "err_no", "error_code"] {
        let Some(value) = j.get(key) else {
            continue;
        };
        let code = match value {
            serde_json::Value::Number(number) => number.as_i64(),
            serde_json::Value::String(raw) => raw.trim().parse::<i64>().ok(),
            _ => None,
        };
        if let Some(code) = code {
            if code != 0 {
                return Err(EngineError::UpstreamRejected { code: code as i32 });
            }
        }
    }
    Ok(())
}

/// First array found under the candidate paths (fallback chains only, so a
/// changed upstream shape degrades to an empty list rather than an error).
fn find_rows<'a>(value: &'a serde_json::Value, paths: &[&[&str]]) -> Vec<&'a serde_json::Value> {
    for path in paths {
        let mut cursor = value;
        let mut ok = true;
        for key in *path {
            match cursor.get(*key) {
                Some(next) => cursor = next,
                None => {
                    ok = false;
                    break;
                }
            }
        }
        if ok {
            if let Some(rows) = cursor.as_array() {
                return rows.iter().collect();
            }
        }
    }
    Vec::new()
}

/// A row may nest the usable object under `video_data` or `book_info`.
fn unwrap_row(row: &serde_json::Value) -> &serde_json::Value {
    row.get("subscribe_data")
        .or_else(|| row.get("video_data"))
        .or_else(|| row.get("book_info"))
        .filter(|value| value.is_object())
        .unwrap_or(row)
}

/// Reservation rows with only an unpublished `item_id` stay addressable in the
/// UI as `reservation:<id>`; rows that already carry a series/book id are left
/// untouched so favourites and reservations share the same card identity.
fn reservation_series(row: &serde_json::Value) -> Option<CloudSeries> {
    let mut series = favorite_series(row)?;
    let obj = unwrap_row(row);
    let has_series_id = !string_of(row, &["book_id", "series_id"]).is_empty()
        || !string_of(obj, &["book_id", "series_id"]).is_empty();
    if !has_series_id {
        let item_id = pick_string(&[obj, row], &["item_id"]);
        if !item_id.is_empty() {
            series.id = format!("reservation:{item_id}");
        }
    }
    Some(series)
}

/// Online/upcoming status of a row: `true` for `1` / `"1"` / `"true"` spellings.
fn online_flag(row: &serde_json::Value) -> Option<bool> {
    let obj = unwrap_row(row);
    ["is_online", "online_status", "upcoming"]
        .iter()
        .find_map(|key| {
            let value = row.get(*key).or_else(|| obj.get(*key))?;
            match value {
                serde_json::Value::Bool(flag) => Some(*flag),
                serde_json::Value::Number(number) => Some(number.as_i64().unwrap_or(0) != 0),
                serde_json::Value::String(raw) => {
                    Some(raw.trim() == "1" || raw.trim().eq_ignore_ascii_case("true"))
                }
                _ => None,
            }
        })
}

/// Epoch value below `10^11` is in seconds — lift it to milliseconds.
fn normalize_timestamp(value: u64) -> u64 {
    if value > 0 && value < 100_000_000_000 {
        value * 1000
    } else {
        value
    }
}

/// First non-blank string among `keys` (string or integer spellings).
fn string_of(value: &serde_json::Value, keys: &[&str]) -> String {
    for key in keys {
        match value.get(*key) {
            Some(serde_json::Value::String(raw)) => {
                let trimmed = raw.trim();
                if !trimmed.is_empty() {
                    return trimmed.to_string();
                }
            }
            Some(serde_json::Value::Number(number)) => return number.to_string(),
            _ => {}
        }
    }
    String::new()
}

/// [`string_of`] across several candidate objects, first hit wins.
fn pick_string(values: &[&serde_json::Value], keys: &[&str]) -> String {
    values
        .iter()
        .map(|value| string_of(value, keys))
        .find(|found| !found.is_empty())
        .unwrap_or_default()
}

/// [`u64_of`] across several candidate objects, first hit wins.
fn pick_u64(values: &[&serde_json::Value], keys: &[&str]) -> u64 {
    values
        .iter()
        .map(|value| u64_of(value, keys))
        .find(|found| *found != 0)
        .unwrap_or(0)
}

/// First non-negative integer among `keys`, default `0`.
fn u64_of(value: &serde_json::Value, keys: &[&str]) -> u64 {
    for key in keys {
        let Some(number) = value.get(*key) else {
            continue;
        };
        let parsed = match number {
            serde_json::Value::Number(number) => number
                .as_u64()
                .or_else(|| number.as_i64().map(|n| n.max(0) as u64)),
            serde_json::Value::String(raw) => raw.trim().parse::<u64>().ok(),
            _ => None,
        };
        if let Some(parsed) = parsed {
            return parsed;
        }
    }
    0
}
