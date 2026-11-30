// SPDX-License-Identifier: GPL-3.0-only
// LAN phone-input HTTP server: one-use short-lived form (no cookies/credentials).
// Port of PhoneSearchServer.kt (hongguoTV commit 101dc55). GPL-3.0-only.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::response::{Html, IntoResponse};
use axum::routing::{get, post};
use axum::Router;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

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

pub type OnQuery = Arc<dyn Fn(Option<String>, Option<String>) + Send + Sync>;

#[derive(Clone)]
pub struct PhoneState {
    pub token: Arc<String>,
    pub consumed: Arc<AtomicBool>,
    pub on_query: OnQuery,
    pub page_title: Arc<String>,
    pub page_prompt: Arc<String>,
    pub placeholder: Arc<String>,
}

fn page(_title: &str, body: &str) -> String {
    format!(
        "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>红果 TV · 手机输入</title><style>body{{font:18px sans-serif;background:#24150f;color:#f4f5f8;max-width:500px;margin:40px auto;padding:20px}}input,button{{box-sizing:border-box;width:100%;font:inherit;padding:16px;margin:10px 0;border-radius:8px}}button{{background:#bd4d16;color:white;border:0}}p{{line-height:1.6}}</style></head><body>{body}</body></html>",
        body = body
    )
}

async fn form(Path(t): Path<String>, State(st): State<PhoneState>) -> impl IntoResponse {
    if t != *st.token {
        return (StatusCode::NOT_FOUND, Html(page("红果 TV", "页面不存在"))).into_response();
    }
    if st.consumed.load(Ordering::SeqCst) {
        return (StatusCode::GONE, Html(page("红果 TV", "二维码已失效"))).into_response();
    }
    let body = format!(
        "<h1>{t}</h1><p>{p}</p><form method=\"post\" action=\"/{tok}/submit\"><input name=\"query\" maxlength=\"80\" placeholder=\"{ph}\" autocomplete=\"off\"><button>发送到电视</button></form><p>页面仅在电视的手机输入窗口打开期间有效，最长 5 分钟。</p>",
        t = st.page_title,
        p = st.page_prompt,
        tok = st.token,
        ph = st.placeholder,
    );
    (StatusCode::OK, Html(page("红果 TV", &body))).into_response()
}

async fn submit(Path(t): Path<String>, State(st): State<PhoneState>, body: String) -> impl IntoResponse {
    if t != *st.token {
        return (StatusCode::NOT_FOUND, Html(page("红果 TV", "页面不存在"))).into_response();
    }
    if st.consumed.load(Ordering::SeqCst) {
        return (StatusCode::GONE, Html(page("红果 TV", "二维码已失效"))).into_response();
    }
    let mut query: Option<String> = None;
    for pair in body.split('&') {
        let mut it = pair.splitn(2, '=');
        let k = it.next().unwrap_or("");
        let v = it.next().unwrap_or("");
        if k == "query" {
            query = Some(decode(v).trim().to_string());
        }
    }
    let q = query.clone();
    if q.as_deref().map(|s| s.is_empty()).unwrap_or(true) {
        return (StatusCode::BAD_REQUEST, Html(page("红果 TV", "请至少填写一项"))).into_response();
    }
    if !st.consumed.compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst).is_ok() {
        return (StatusCode::GONE, Html(page("红果 TV", "二维码已失效"))).into_response();
    }
    (st.on_query)(query, None);
    (
        StatusCode::OK,
        Html(page("红果 TV", "<h1>已发送到电视</h1><p>请回到电视查看结果。</p>")),
    )
        .into_response()
}

fn decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < b.len() {
        match b[i] {
            b'+' => {
                out.push(b' ');
                i += 1;
            }
            b'%' if i + 2 < b.len() => {
                let h = (b[i + 1] as char).to_digit(16);
                let l = (b[i + 2] as char).to_digit(16);
                if let (Some(h), Some(l)) = (h, l) {
                    out.push((h * 16 + l) as u8);
                    i += 3;
                } else {
                    out.push(b[i]);
                    i += 1;
                }
            }
            c => {
                out.push(c);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Build the phone-input router. `token` is the one-use path token.
pub fn router(token: String, on_query: OnQuery) -> (Router, PhoneState) {
    let state = PhoneState {
        token: Arc::new(token.clone()),
        consumed: Arc::new(AtomicBool::new(false)),
        on_query,
        page_title: Arc::new("在电视上搜索".into()),
        page_prompt: Arc::new("输入剧名，电视会搜索全部短剧和漫剧。".into()),
        placeholder: Arc::new("输入剧名或关键词".into()),
    };
    let r = Router::new()
        .route("/{token}", get(form))
        .route("/{token}/submit", post(submit))
        .with_state(state.clone());
    (r, state)
}