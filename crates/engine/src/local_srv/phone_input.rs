// SPDX-License-Identifier: GPL-3.0-only
// On-demand LAN phone-input server: a one-use-style form the phone opens on the
// TV's LAN address and posts a search query back through a broadcast channel.
// Port of PhoneSearchServer.kt (hongguoTV commit 101dc55): RFC1918-only bind
// address, random token path, strict `Origin` check and immediate shutdown.
// GPL-3.0-only.

use crate::error::EngineError;
use axum::body::Bytes;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::Router;
use base64::Engine as _;
use std::net::{Ipv4Addr, SocketAddr};
use tokio::net::TcpListener;
use tokio::sync::{broadcast, oneshot};
use tokio::task::JoinHandle;

/// Characters a phone-submitted query may carry.
pub const MAX_QUERY_CHARS: usize = 120;
/// Length of the URL-safe path token.
pub const TOKEN_CHARS: usize = 16;
/// Capacity of the query broadcast channel.
const QUERY_CHANNEL: usize = 8;

pub const SSDP_DESCRIPTION: &str = r#"<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <specVersion><major>1</major><minor>0</minor></specVersion>
  <device>
    <deviceType>urn:schemas-upnp-org:device:basic:1</deviceType>
    <friendlyName>Redfruit TV</friendlyName>
    <manufacturer>Redfruit</manufacturer>
    <modelName>Redfruit TV</modelName>
  </device>
</root>"#;

const FORM_PAGE: &str = r#"<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="light dark"><title>红果 TV · 手机输入</title>
<style>
:root{--bg:#f5f5f7;--panel:#fff;--fg:#111114;--muted:#6e6e76;--line:#d8d8dd;--accent:#bd4d16;--accent-fg:#fff}
@media (prefers-color-scheme:dark){:root{--bg:#111114;--panel:#1c1c21;--fg:#f5f5f7;--muted:#9a9aa2;--line:#2f2f36;--accent:#e2662c;--accent-fg:#16110d}}
*{box-sizing:border-box}
html,body{margin:0;padding:0}
body{background:var(--bg);color:var(--fg);font:17px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text","PingFang SC","Helvetica Neue",sans-serif;
min-height:100vh;display:flex;align-items:center;justify-content:center;padding:24px}
main{width:100%;max-width:460px;background:var(--panel);border-radius:20px;padding:28px 24px;
box-shadow:0 12px 40px rgba(0,0,0,.16)}
h1{margin:0 0 6px;font-size:26px;letter-spacing:-.4px}
.sub{margin:0 0 22px;color:var(--muted);font-size:14px;line-height:1.45}
label{display:block;font-size:13px;font-weight:600;text-transform:uppercase;letter-spacing:.6px;color:var(--muted);margin-bottom:8px}
input[type=search]{width:100%;font:inherit;padding:16px 18px;border-radius:14px;border:1px solid var(--line);
background:var(--bg);color:var(--fg);-webkit-appearance:none;appearance:none}
input[type=search]:focus{outline:2px solid var(--accent);outline-offset:2px}
button{width:100%;margin-top:14px;font:inherit;font-weight:600;padding:16px;border:0;border-radius:14px;
background:var(--accent);color:var(--accent-fg)}
button:active{opacity:.85}
p.note{margin:18px 0 0;color:var(--muted);font-size:12px;line-height:1.5}
</style></head><body><main>
<h1>在电视上搜索<br>Search on TV</h1>
<p class="sub">输入剧名，电视会搜索全部短剧和漫剧。<br>Type a title and your TV searches every series.</p>
<form method="post" action="/__TOKEN__/submit" autocomplete="off">
<label for="q">关键词 · Keyword</label>
<input id="q" name="query" type="search" maxlength="120" autofocus autocomplete="off"
 enterkeyhint="search" inputmode="search" placeholder="输入剧名或关键词 · Title or keyword">
<button type="submit">发送到电视 · Send to TV</button>
</form>
<p class="note">页面仅在电视的手机输入窗口打开期间有效。<br>This page only works while the phone-input panel is open on the TV.</p>
</main></body></html>"#;

const DONE_PAGE: &str = r#"<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="light dark"><title>红果 TV · 已发送</title>
<style>
:root{--bg:#f5f5f7;--panel:#fff;--fg:#111114;--muted:#6e6e76;--accent:#bd4d16}
@media (prefers-color-scheme:dark){:root{--bg:#111114;--panel:#1c1c21;--fg:#f5f5f7;--muted:#9a9aa2;--accent:#e2662c}}
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:24px;
background:var(--bg);color:var(--fg);font:17px/1.5 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif}
main{max-width:420px;background:var(--panel);border-radius:20px;padding:28px 24px;text-align:center}
h1{margin:0 0 8px;font-size:24px;color:var(--accent)}
p{margin:0;color:var(--muted);font-size:14px}
</style></head><body><main>
<h1>已发送到电视 · Sent</h1>
<p>请回到电视查看结果。<br>Go back to your TV to see the results.</p>
</main></body></html>"#;

#[derive(Clone)]
pub struct PhoneState {
    pub token: String,
    pub origin: String,
    pub queries: broadcast::Sender<String>,
}

/// Accept only private RFC1918 IPv4 literals.
///
/// `10.0.0.0/8`, `172.16.0.0/12` and `192.168.0.0/16`; loopback, link-local,
/// public and malformed addresses are refused (ANDROID_COMPATIBILITY rule).
pub fn validate_lan_ipv4(value: &str) -> Result<Ipv4Addr, EngineError> {
    let ip: Ipv4Addr = value
        .trim()
        .parse()
        .map_err(|_| EngineError::InvalidModel("lan address must be an IPv4 literal".into()))?;
    let [a, b, _, _] = ip.octets();
    let private = a == 10
        || (a == 172 && (16..=31).contains(&b))
        || (a == 192 && b == 168);
    if !private {
        return Err(EngineError::InvalidModel(
            "lan address must be a private RFC1918 address".into(),
        ));
    }
    Ok(ip)
}

/// One live phone-input listener.
pub struct PhoneInputSession {
    url: String,
    token: String,
    port: u16,
    origin: String,
    queries: broadcast::Sender<String>,
    stop: Option<oneshot::Sender<()>>,
    task: Option<JoinHandle<()>>,
}

impl PhoneInputSession {
    pub fn url(&self) -> &str {
        &self.url
    }

    pub fn token(&self) -> &str {
        &self.token
    }

    pub fn port(&self) -> u16 {
        self.port
    }

    /// Exact `Origin` a same-page post carries.
    pub fn origin(&self) -> &str {
        &self.origin
    }

    pub fn subscribe(&self) -> broadcast::Receiver<String> {
        self.queries.subscribe()
    }

    pub fn sender(&self) -> broadcast::Sender<String> {
        self.queries.clone()
    }

    /// Close the TCP listener and wait for it to go away.
    pub async fn stop(mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(task) = self.task.take() {
            let _ = task.await;
        }
    }
}

impl Drop for PhoneInputSession {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(task) = self.task.take() {
            task.abort();
        }
    }
}

/// Bind `0.0.0.0:0` and serve the phone form for one search session.
pub async fn start_phone_input(lan_ipv4: &str) -> Result<PhoneInputSession, EngineError> {
    let ip = validate_lan_ipv4(lan_ipv4)?;
    let listener = TcpListener::bind(SocketAddr::from(([0, 0, 0, 0], 0)))
        .await
        .map_err(|error| EngineError::Http(format!("cannot bind phone input: {error}")))?;
    let port = listener
        .local_addr()
        .map_err(|error| EngineError::Http(format!("no phone-input address: {error}")))?
        .port();
    let origin = format!("http://{ip}:{port}");
    let token = random_token();
    let (queries, _) = broadcast::channel(QUERY_CHANNEL);
    let app = router(PhoneState {
        token: token.clone(),
        origin: origin.clone(),
        queries: queries.clone(),
    });
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(async move {
        let served = axum::serve(listener, app).with_graceful_shutdown(async move {
            let _ = stopped.await;
        });
        let _ = served.await;
    });
    Ok(PhoneInputSession {
        url: format!("{origin}/{token}"),
        token,
        port,
        origin,
        queries,
        stop: Some(stop),
        task: Some(task),
    })
}

/// 16 URL-safe characters derived from 96 bits of entropy.
fn random_token() -> String {
    use rand::RngCore;
    let mut bytes = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut bytes);
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes)
}

/// Build the phone-input router for an already-bound listener.
pub fn router(state: PhoneState) -> Router {
    Router::new()
        .route("/{token}", get(form))
        .route("/{token}/submit", post(submit))
        .with_state(state)
}

async fn form(Path(token): Path<String>, State(state): State<PhoneState>) -> Response {
    if token != state.token {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    (
        StatusCode::OK,
        [(axum::http::header::CACHE_CONTROL, "no-store")],
        Html(FORM_PAGE.replace("__TOKEN__", &state.token)),
    )
        .into_response()
}

async fn submit(
    Path(token): Path<String>,
    State(state): State<PhoneState>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if token != state.token {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    // Strict origin check: same-page posts send the exact origin, older clients
    // omit it entirely. Anything else is a cross-site forgery attempt.
    if let Some(origin) = headers.get(axum::http::header::ORIGIN) {
        let origin = origin.to_str().unwrap_or("");
        if origin != state.origin {
            return (StatusCode::FORBIDDEN, "origin rejected").into_response();
        }
    }
    let Some(query) = parse_query(&body) else {
        return (StatusCode::BAD_REQUEST, "invalid query").into_response();
    };
    let _ = state.queries.send(query);
    (
        StatusCode::OK,
        [(axum::http::header::CACHE_CONTROL, "no-store")],
        Html(DONE_PAGE),
    )
        .into_response()
}

/// Extract, trim and validate the `query` form field.
fn parse_query(body: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(body).ok()?;
    let raw = text.split('&').find_map(|pair| {
        let (name, value) = pair.split_once('=')?;
        if name == "query" {
            Some(value)
        } else {
            None
        }
    })?;
    let decoded = percent_decode(raw);
    let query = decoded.trim();
    let chars = query.chars().count();
    if !(1..=MAX_QUERY_CHARS).contains(&chars) || query.chars().any(char::is_control) {
        return None;
    }
    Some(query.to_string())
}

fn percent_decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        match bytes[index] {
            b'+' => {
                out.push(b' ');
                index += 1;
            }
            b'%' if index + 2 < bytes.len() => {
                let high = (bytes[index + 1] as char).to_digit(16);
                let low = (bytes[index + 2] as char).to_digit(16);
                match (high, low) {
                    (Some(high), Some(low)) => {
                        out.push((high * 16 + low) as u8);
                        index += 3;
                    }
                    _ => {
                        out.push(bytes[index]);
                        index += 1;
                    }
                }
            }
            byte => {
                out.push(byte);
                index += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}
