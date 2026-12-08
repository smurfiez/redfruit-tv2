// SPDX-License-Identifier: GPL-3.0-only
// LAN phone-input server: a mobile search page the phone opens on the TV's LAN
// address. It posts queries up through a broadcast channel, polls the TV's
// search results back down and posts the one the user taps for playback.
// Covers are proxied through the same listener so the phone never talks to the
// vendor CDN. The path and port are static so a phone can bookmark the page.
// Strict `Origin` checks keep cross-site posts out.
// GPL-3.0-only.

use crate::error::EngineError;
use crate::local_srv::image_proxy::{
    build_image_client, fetch_image, validate_image_url, Image, IMAGE_REFERER,
};
use axum::body::Bytes;
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Redirect, Response};
use axum::routing::{get, post};
use axum::Router;
use serde::Serialize;
use std::collections::VecDeque;
use std::net::{Ipv4Addr, SocketAddr};
use std::ops::RangeInclusive;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use tokio::net::TcpListener;
use tokio::sync::{broadcast, oneshot, RwLock};
use tokio::task::JoinHandle;

/// Preferred static port for the phone-input page.
pub const DEFAULT_PORT: u16 = 18765;
/// Static ports tried in order before falling back to an OS-assigned port.
pub const FALLBACK_PORT_RANGE: RangeInclusive<u16> = 18765..=18775;
/// Static, bookmarkable path token (`http://<ip>:<port>/search`).
pub const STATIC_TOKEN: &str = "search";
/// Characters a phone-submitted query may carry.
pub const MAX_QUERY_CHARS: usize = 120;
/// Length of the static URL-safe path token.
pub const TOKEN_CHARS: usize = 6;
/// Capacity of the query broadcast channel: a burst of submits must not drop a
/// query before the TV polls it.
const QUERY_CHANNEL: usize = 32;
/// Capacity of the pick broadcast channel: a tap must survive one slow UI frame.
const PICK_CHANNEL: usize = 16;
/// Longest `series_id` / `first_episode_id` the phone may post.
const MAX_ID_CHARS: usize = 64;
/// In-memory budget of the cover images the phone page requests through us.
pub const COVER_CACHE_BYTES: usize = 8 * 1024 * 1024;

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
<meta name="color-scheme" content="light dark"><title>红果 TV · 手机搜索</title>
<style>
:root{--bg:#f5f5f7;--panel:#fff;--fg:#111114;--muted:#6e6e76;--line:#d8d8dd;--accent:#bd4d16;--accent-fg:#fff;--ok:#1d7a46;--err:#c0342b}
@media (prefers-color-scheme:dark){:root{--bg:#111114;--panel:#1c1c21;--fg:#f5f5f7;--muted:#9a9aa2;--line:#2f2f36;--accent:#e2662c;--accent-fg:#16110d;--ok:#5ed294;--err:#ff8a80}}
*{box-sizing:border-box}
html,body{margin:0;padding:0}
body{background:var(--bg);color:var(--fg);font:17px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text","PingFang SC","Helvetica Neue",sans-serif;
min-height:100vh;display:flex;justify-content:center;padding:24px}
main{width:100%;max-width:460px;background:var(--panel);border-radius:20px;padding:28px 24px;
box-shadow:0 12px 40px rgba(0,0,0,.16);align-self:flex-start}
h1{margin:0 0 6px;font-size:26px;letter-spacing:-.4px}
.sub{margin:0 0 22px;color:var(--muted);font-size:14px;line-height:1.45}
label{display:block;font-size:13px;font-weight:600;text-transform:uppercase;letter-spacing:.6px;color:var(--muted);margin-bottom:8px}
input[type=search]{width:100%;font:inherit;padding:16px 18px;border-radius:14px;border:1px solid var(--line);
background:var(--bg);color:var(--fg);-webkit-appearance:none;appearance:none}
input[type=search]:focus{outline:2px solid var(--accent);outline-offset:2px}
button{width:100%;margin-top:14px;font:inherit;font-weight:600;padding:16px;border:0;border-radius:14px;
background:var(--accent);color:var(--accent-fg)}
button:active{opacity:.85}
p.status{margin:14px 0 0;min-height:1.4em;font-size:13px;line-height:1.4;color:var(--muted)}
p.status.ok{color:var(--ok)}
p.status.err{color:var(--err)}
p.hint{margin:18px 0 10px;color:var(--muted);font-size:13px;line-height:1.45}
ul.cards{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:10px}
li.card{display:flex;align-items:center;gap:12px;padding:10px;border-radius:14px;border:1px solid var(--line);
background:var(--bg);cursor:pointer}
li.card:active,li.card.playing{border-color:var(--accent)}
li.card:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
.tile{flex:0 0 auto;width:58px;height:78px;border-radius:10px;overflow:hidden;background:var(--line);
display:flex;align-items:center;justify-content:center;color:var(--muted);font-size:22px}
.tile img{width:100%;height:100%;object-fit:cover;display:block}
.text{min-width:0}
p.title{margin:0;font-size:15px;font-weight:600;line-height:1.3;overflow:hidden;text-overflow:ellipsis;
display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical}
p.meta{margin:4px 0 0;font-size:12px;color:var(--muted)}
</style></head><body><main>
<h1>在电视上搜索<br>Search on TV</h1>
<p class="sub">输入剧名，或粘贴红果分享的链接；点一部就在电视上播放。<br>Type a title or paste a shared link, then tap a result to play it on the TV.</p>
<form method="post" action="/__TOKEN__/submit" autocomplete="off">
<label for="q">关键词 · Keyword</label>
<input id="q" name="query" type="search" maxlength="120" autofocus autocomplete="off"
 enterkeyhint="search" inputmode="search" placeholder="输入剧名或关键词 · Title or keyword">
<button type="submit">搜索 · Search</button>
</form>
<p id="status" class="status" role="status" aria-live="polite">__STATUS__</p>
<p id="hint" class="hint">Results appear here. Tap a series to play it on the TV.</p>
<ul id="results" class="cards"></ul>
<script>
(() => {
  const form = document.querySelector('form');
  const q = document.getElementById('q');
  const status = document.getElementById('status');
  const hint = document.getElementById('hint');
  const results = document.getElementById('results');
  const IDLE_COPY = 'Results appear here. Tap a series to play it on the TV.';
  let polling = 0;
  let failures = 0;
  // Seq of the last submit this page made; a snapshot for another seq is
  // either an answer we already replaced or a page load catching up (0).
  let lastSeq = 0;
  // What the list currently shows. Rebuilding it for an unchanged snapshot
  // destroys every cover <img>, which the eye reads as a twice-a-second flash.
  let lastRender = '';

  function clear(node) {
    while (node.firstChild) node.removeChild(node.firstChild);
  }

  function setHint(text) {
    hint.textContent = text;
  }

  function placeholder(row) {
    const tile = document.createElement('div');
    tile.className = 'tile tile-empty';
    tile.textContent = '🎬';
    if (row.firstChild) row.replaceChild(tile, row.firstChild);
  }

  function renderCard(item) {
    const row = document.createElement('li');
    row.className = 'card';
    row.tabIndex = 0;

    const tile = document.createElement('div');
    tile.className = 'tile';
    const img = document.createElement('img');
    img.alt = '';
    img.loading = 'lazy';
    img.src = item.cover;
    img.addEventListener('error', () => placeholder(row));
    tile.appendChild(img);
    row.appendChild(tile);

    const text = document.createElement('div');
    text.className = 'text';
    const title = document.createElement('p');
    title.className = 'title';
    title.textContent = item.title;
    const meta = document.createElement('p');
    meta.className = 'meta';
    meta.textContent = item.episode_count + ' eps';
    text.appendChild(title);
    text.appendChild(meta);
    row.appendChild(text);

    let played = false;
    async function play() {
      if (played) return;
      played = true;
      row.classList.add('playing');
      meta.textContent = '在电视上播放… · Playing on TV';
      try {
        const res = await fetch('/__TOKEN__/play', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-Requested-With': 'fetch' },
          body: JSON.stringify({
            series_id: item.series_id,
            title: item.title,
            first_episode_id: item.first_episode_id
          })
        });
        if (!res.ok) throw new Error('HTTP ' + res.status);
      } catch (err) {
        played = false;
        row.classList.remove('playing');
        meta.textContent = '电视未响应 · TV not responding';
      }
    }

    row.addEventListener('click', play);
    row.addEventListener('keydown', (event) => {
      if (event.key === 'Enter' || event.key === ' ') {
        event.preventDefault();
        play();
      }
    });
    return row;
  }

  function render(snapshot) {
    clear(results);
    if (snapshot.state === 'error') {
      setHint(snapshot.error || '搜索失败 · Search failed');
      return;
    }
    if (snapshot.state !== 'ready') {
      setHint(snapshot.state === 'loading' ? '搜索中… · Searching…' : IDLE_COPY);
      return;
    }
    const items = snapshot.items || [];
    if (!items.length) {
      setHint('没有结果 · No results');
      return;
    }
    setHint(items.length + ' 个结果 · results');
    for (const item of items) results.appendChild(renderCard(item));
  }

  async function poll() {
    if (document.visibilityState === 'hidden') return;
    try {
      const res = await fetch('/__TOKEN__/results', {
        headers: { 'X-Requested-With': 'fetch' }
      });
      if (!res.ok) throw new Error('HTTP ' + res.status);
      const snapshot = await res.json();
      failures = 0;
      // Only the seq this page submitted owns the list. Search runs on submit,
      // so editing the box must not hide the results already on screen.
      if (lastSeq && snapshot.seq !== lastSeq) return;
      // Polling is for freshness, not repainting: an unchanged snapshot keeps
      // the current cards (and their loaded images) in place.
      const signature = snapshot.seq + '|' + snapshot.state + '|' +
        (snapshot.error || '') + '|' + JSON.stringify(snapshot.items || []);
      if (signature === lastRender) return;
      lastRender = signature;
      render(snapshot);
    } catch (err) {
      failures += 1;
      if (failures >= 20) {
        status.className = 'status err';
        status.textContent = '';
        setHint('电视未响应 · TV not responding');
      }
    }
  }

  function startPolling() {
    if (polling) return;
    polling = setInterval(poll, 500);
  }

  async function submit(query) {
    status.className = 'status';
    status.textContent = '发送中… · Sending…';
    try {
      const res = await fetch('/__TOKEN__/submit', {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'X-Requested-With': 'fetch' },
        body: 'query=' + encodeURIComponent(query)
      });
      if (!res.ok) throw new Error('HTTP ' + res.status);
      const answer = await res.json().catch(() => ({}));
      if (typeof answer.seq === 'number') lastSeq = answer.seq;
      // The next poll must paint the new search even if it looks like the last.
      lastRender = '';
      // A pasted share message is searched by the title inside its 《…》, so
      // showing the answer's query tells the user what the TV is looking for.
      if (typeof answer.query === 'string' && answer.query) q.value = answer.query;
      failures = 0;
      status.className = 'status ok';
      status.textContent = '已发送到电视 · Sent to TV';
      clear(results);
      setHint('搜索中… · Searching…');
      startPolling();
      poll();
    } catch (err) {
      // The TV may still have taken the submit; accept whatever it reports.
      lastSeq = 0;
      lastRender = '';
      status.className = 'status err';
      status.textContent = '发送失败，请重试 · Could not reach the TV, try again';
    }
  }

  form.addEventListener('submit', (event) => {
    event.preventDefault();
    const query = q.value.trim();
    if (!query) {
      status.className = 'status err';
      status.textContent = '请输入关键词 · Enter a keyword';
      return;
    }
    submit(query);
  });

  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible') poll();
  });

  startPolling();
})();
</script>
</main></body></html>"#;

/// One query a phone submitted, tagged with the sequence its results carry.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PhoneQuery {
    pub seq: u32,
    pub query: String,
}

/// One series the user tapped on the phone page.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PhonePick {
    pub series_id: String,
    pub title: String,
    pub first_episode_id: String,
}

/// One search result as the TV answers it back to the phone page.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PhoneResultItem {
    pub series_id: String,
    pub title: String,
    pub cover_url: String,
    pub episode_count: u32,
    pub first_episode_id: String,
}

/// What the phone page should be showing for the current sequence.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum PhoneResultsState {
    #[default]
    Idle,
    Loading,
    Ready,
    Error,
}

/// The snapshot `/results` answers with.
#[derive(Clone, Debug, Default)]
pub struct PhoneResults {
    seq: u32,
    query: String,
    state: PhoneResultsState,
    error: Option<String>,
    items: Vec<PhoneResultItem>,
    /// Serialized `/results` body, rebuilt only when the snapshot changes.
    rendered: Option<Bytes>,
}

/// Bounded in-memory FIFO cover cache served to the phone page.
#[derive(Default)]
pub struct CoverCache {
    entries: VecDeque<(String, Arc<Image>)>,
    bytes: usize,
}

impl CoverCache {
    fn get(&self, url: &str) -> Option<Arc<Image>> {
        self.entries
            .iter()
            .find(|(key, _)| key == url)
            .map(|(_, image)| Arc::clone(image))
    }

    fn put(&mut self, url: String, image: Arc<Image>) {
        if image.bytes.len() > COVER_CACHE_BYTES {
            return;
        }
        self.bytes += image.bytes.len();
        self.entries.push_back((url, image));
        while self.bytes > COVER_CACHE_BYTES {
            let Some((_, evicted)) = self.entries.pop_front() else {
                break;
            };
            self.bytes = self.bytes.saturating_sub(evicted.bytes.len());
        }
    }
}

#[derive(Clone)]
pub struct PhoneState {
    pub token: String,
    pub origin: String,
    pub queries: broadcast::Sender<PhoneQuery>,
    pub picks: broadcast::Sender<PhonePick>,
    pub results: Arc<RwLock<PhoneResults>>,
    pub seq: Arc<AtomicU32>,
    pub covers: Arc<Mutex<CoverCache>>,
    pub client: reqwest::Client,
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
    queries: broadcast::Sender<PhoneQuery>,
    picks: broadcast::Sender<PhonePick>,
    results: Arc<RwLock<PhoneResults>>,
    seq: Arc<AtomicU32>,
    covers: Arc<Mutex<CoverCache>>,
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

    pub fn subscribe_queries(&self) -> broadcast::Receiver<PhoneQuery> {
        self.queries.subscribe()
    }

    pub fn subscribe_picks(&self) -> broadcast::Receiver<PhonePick> {
        self.picks.subscribe()
    }

    pub fn sender(&self) -> broadcast::Sender<PhoneQuery> {
        self.queries.clone()
    }

    /// Answer the phone page's outstanding query.
    ///
    /// Returns `false` when `seq` is stale: another submit already started, so
    /// these results belong to a keyword the user has since replaced.
    pub async fn publish_results(
        &self,
        seq: u32,
        items: Vec<PhoneResultItem>,
        error: Option<String>,
    ) -> bool {
        let mut snapshot = self.results.write().await;
        let latest = self.seq.load(Ordering::SeqCst);
        if latest != seq || snapshot.seq != seq {
            return false;
        }
        snapshot.state = if error.is_some() {
            PhoneResultsState::Error
        } else {
            PhoneResultsState::Ready
        };
        snapshot.error = error;
        snapshot.items = items;
        // The page must not keep seeing the previous snapshot's rendered body.
        snapshot.rendered = None;
        true
    }

    /// Close the TCP listener and wait for it to go away.
    pub async fn stop(mut self) {
        // Free the cached covers the phone page pulled through us.
        if let Ok(mut covers) = self.covers.lock() {
            covers.entries.clear();
            covers.bytes = 0;
        }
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

/// Bind the static phone-input port, walking the fallback range before the
/// last resort of an OS-assigned port. A phone bookmark keeps working across
/// TV restarts as long as the preferred port is free.
pub async fn bind_static_listener() -> Result<TcpListener, EngineError> {
    for port in FALLBACK_PORT_RANGE {
        let address = SocketAddr::from(([0, 0, 0, 0], port));
        if let Ok(listener) = TcpListener::bind(address).await {
            return Ok(listener);
        }
    }
    TcpListener::bind(SocketAddr::from(([0, 0, 0, 0], 0)))
        .await
        .map_err(|error| EngineError::Http(format!("cannot bind phone input: {error}")))
}

/// Serve the static `/search` page on the LAN and broadcast submitted queries.
pub async fn start_phone_input(lan_ipv4: &str) -> Result<PhoneInputSession, EngineError> {
    let ip = validate_lan_ipv4(lan_ipv4)?;
    let listener = bind_static_listener().await?;
    let port = listener
        .local_addr()
        .map_err(|error| EngineError::Http(format!("no phone-input address: {error}")))?
        .port();
    let origin = format!("http://{ip}:{port}");
    let token = STATIC_TOKEN.to_string();
    // Every handle is shared between the router (moved below) and the session
    // the TV keeps, so both observe the same query/result sequence.
    let (queries, _) = broadcast::channel(QUERY_CHANNEL);
    let (picks, _) = broadcast::channel(PICK_CHANNEL);
    let results = Arc::new(RwLock::new(PhoneResults::default()));
    let seq = Arc::new(AtomicU32::new(0));
    let covers = Arc::new(Mutex::new(CoverCache::default()));
    let client = build_image_client()?;
    let app = router(PhoneState {
        token: token.clone(),
        origin: origin.clone(),
        queries: queries.clone(),
        picks: picks.clone(),
        results: Arc::clone(&results),
        seq: Arc::clone(&seq),
        covers: Arc::clone(&covers),
        client,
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
        picks,
        results,
        seq,
        covers,
        stop: Some(stop),
        task: Some(task),
    })
}

/// Build the phone-input router for an already-bound listener.
pub fn router(state: PhoneState) -> Router {
    Router::new()
        .route("/", get(root))
        .route("/{token}", get(form))
        .route("/{token}/submit", post(submit))
        .route("/{token}/results", get(results))
        .route("/{token}/play", post(play))
        .route("/{token}/cover", get(cover))
        .with_state(state)
}

/// A user who types just `http://<ip>:<port>` lands on the page.
async fn root(State(state): State<PhoneState>) -> Response {
    Redirect::temporary(&format!("/{}", state.token)).into_response()
}

fn form_html(token: &str, status: &str) -> String {
    FORM_PAGE
        .replace("__TOKEN__", token)
        .replace("__STATUS__", status)
}

async fn form(Path(token): Path<String>, State(state): State<PhoneState>) -> Response {
    if token != state.token {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    (
        StatusCode::OK,
        [(axum::http::header::CACHE_CONTROL, "no-store")],
        Html(form_html(&state.token, "")),
    )
        .into_response()
}

/// Requests from the inline script (and JSON clients) get JSON; the plain
/// no-JS form gets the form back with an inline status, never a dead end.
fn wants_json(headers: &HeaderMap) -> bool {
    if headers
        .get("x-requested-with")
        .and_then(|value| value.to_str().ok())
        == Some("fetch")
    {
        return true;
    }
    headers
        .get(axum::http::header::ACCEPT)
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value.contains("application/json"))
}

/// Same-page posts carry the exact origin; anything else is cross-site.
fn origin_allowed(headers: &HeaderMap, state: &PhoneState) -> bool {
    match headers.get(axum::http::header::ORIGIN) {
        Some(origin) => origin.to_str().unwrap_or("") == state.origin,
        None => true,
    }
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
    // omit it entirely.
    if !origin_allowed(&headers, &state) {
        return (StatusCode::FORBIDDEN, "origin rejected").into_response();
    }
    let Some(query) = parse_query(&body) else {
        return (StatusCode::BAD_REQUEST, "invalid query").into_response();
    };
    // Take the snapshot lock *before* claiming the sequence number, so seq order
    // and snapshot order can never invert. Two overlapping submits that claimed
    // their seq first could otherwise write their snapshots in the opposite
    // order: the older seq would own the snapshot, every publish would be
    // rejected as stale, and the page would sit on "searching" forever.
    let seq = {
        let mut snapshot = state.results.write().await;
        let seq = state.seq.fetch_add(1, Ordering::SeqCst) + 1;
        *snapshot = PhoneResults {
            seq,
            query: query.clone(),
            state: PhoneResultsState::Loading,
            error: None,
            items: Vec::new(),
            rendered: None,
        };
        seq
    };
    let _ = state.queries.send(PhoneQuery {
        seq,
        query: query.clone(),
    });
    let no_store = [(axum::http::header::CACHE_CONTROL, "no-store")];
    if wants_json(&headers) {
        return (
            StatusCode::OK,
            no_store,
            axum::Json(serde_json::json!({ "ok": true, "query": query, "seq": seq })),
        )
            .into_response();
    }
    let status = format!("已发送到电视：{} · Sent to TV", escape_html(&query));
    (
        StatusCode::OK,
        no_store,
        Html(form_html(&state.token, &status)),
    )
        .into_response()
}

/// The current results snapshot, with every cover rewritten to our own proxy.
///
/// The page polls this twice a second, so the JSON is rendered once per
/// snapshot and served as bytes from then on.
async fn results(Path(token): Path<String>, State(state): State<PhoneState>) -> Response {
    if token != state.token {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    // Fast path: a cached render costs one read lock and a refcount bump.
    if let Some(body) = state.results.read().await.rendered.clone() {
        return results_response(body);
    }
    // Cold cache: the write lock serialises the render so exactly one body is
    // built, and the snapshot cannot change under it.
    let body = {
        let mut snapshot = state.results.write().await;
        if let Some(body) = snapshot.rendered.clone() {
            return results_response(body);
        }
        match render_results(&state.token, &snapshot) {
            Ok(body) => {
                snapshot.rendered = Some(body.clone());
                body
            }
            Err(_) => {
                return (StatusCode::INTERNAL_SERVER_ERROR, "results unavailable").into_response()
            }
        }
    };
    results_response(body)
}

/// Serialize a snapshot into the exact `/results` body the page parses.
///
/// The cover URL embeds our token, which is fixed for the life of the session
/// (`STATIC_TOKEN`), so a rendered body stays valid until the snapshot changes.
fn render_results(token: &str, snapshot: &PhoneResults) -> Result<Bytes, serde_json::Error> {
    let items: Vec<serde_json::Value> = snapshot
        .items
        .iter()
        .map(|item| {
            serde_json::json!({
                "series_id": item.series_id,
                "title": item.title,
                "cover": format!(
                    "/{}/cover?u={}",
                    token,
                    urlencoding::encode(&item.cover_url)
                ),
                "episode_count": item.episode_count,
                "first_episode_id": item.first_episode_id,
            })
        })
        .collect();
    let snapshot = serde_json::json!({
        "seq": snapshot.seq,
        "query": snapshot.query,
        "state": snapshot.state,
        "error": snapshot.error,
        "items": items,
    });
    Ok(Bytes::from(serde_json::to_vec(&snapshot)?))
}

/// Serve a pre-rendered `/results` body; `Bytes` stays zero-copy into hyper.
fn results_response(body: Bytes) -> Response {
    (
        StatusCode::OK,
        [
            (axum::http::header::CONTENT_TYPE, "application/json"),
            (axum::http::header::CACHE_CONTROL, "no-store"),
        ],
        body,
    )
        .into_response()
}

async fn play(
    Path(token): Path<String>,
    State(state): State<PhoneState>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if token != state.token {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    if !origin_allowed(&headers, &state) {
        return (StatusCode::FORBIDDEN, "origin rejected").into_response();
    }
    let Some(pick) = parse_pick(&headers, &body) else {
        return (StatusCode::BAD_REQUEST, "invalid pick").into_response();
    };
    let _ = state.picks.send(pick);
    (
        StatusCode::OK,
        [(axum::http::header::CACHE_CONTROL, "no-store")],
        axum::Json(serde_json::json!({ "ok": true })),
    )
        .into_response()
}

#[derive(serde::Deserialize, Default)]
struct CoverParams {
    /// The original absolute https URL, percent-encoded by the page.
    u: String,
}

/// Serve a cover image through the TV so the phone never talks to the CDN.
async fn cover(
    Path(token): Path<String>,
    State(state): State<PhoneState>,
    Query(params): Query<CoverParams>,
) -> Response {
    if token != state.token {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    if validate_image_url(&params.u).is_err() {
        return (
            StatusCode::BAD_REQUEST,
            [(axum::http::header::CACHE_CONTROL, "no-store")],
            "image url rejected",
        )
            .into_response();
    }
    if let Some(hit) = state
        .covers
        .lock()
        .ok()
        .and_then(|cache| cache.get(&params.u))
    {
        return cover_response(hit);
    }
    match fetch_image(&state.client, &params.u, IMAGE_REFERER).await {
        Ok(image) => {
            let image = Arc::new(image);
            if let Ok(mut cache) = state.covers.lock() {
                cache.put(params.u.clone(), Arc::clone(&image));
            }
            cover_response(image)
        }
        Err(_) => (
            StatusCode::BAD_GATEWAY,
            [(axum::http::header::CACHE_CONTROL, "no-store")],
            "upstream image failed",
        )
            .into_response(),
    }
}

/// Turn a cached image into the cover response.
///
/// The image arrives as a shared `Arc`, so the content type and body are the
/// only owned copies; the body is still one `Vec` clone because `Image` owns
/// `Vec<u8>`. Moving `Image::bytes` to `bytes::Bytes` would make it a refcount
/// bump, but that lives in `image_proxy.rs` and is deferred.
fn cover_response(image: Arc<Image>) -> Response {
    (
        StatusCode::OK,
        [
            (axum::http::header::CONTENT_TYPE, image.content_type.clone()),
            (
                axum::http::header::CACHE_CONTROL,
                "public, max-age=86400".to_string(),
            ),
        ],
        image.bytes.clone(),
    )
        .into_response()
}

fn escape_html(value: &str) -> String {
    let mut escaped = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            '&' => escaped.push_str("&amp;"),
            '<' => escaped.push_str("&lt;"),
            '>' => escaped.push_str("&gt;"),
            '"' => escaped.push_str("&quot;"),
            '\'' => escaped.push_str("&#39;"),
            _ => escaped.push(ch),
        }
    }
    escaped
}

/// Extract, trim and validate the `query` form field.
fn parse_query(body: &[u8]) -> Option<String> {
    let fields = parse_fields(body);
    let decoded = fields.iter().find(|(name, _)| name == "query")?.1.clone();
    let trimmed = decoded.trim();
    let query = extract_share_title(trimmed).unwrap_or(trimmed);
    let chars = query.chars().count();
    if !(1..=MAX_QUERY_CHARS).contains(&chars) || query.chars().any(char::is_control) {
        return None;
    }
    Some(query.to_string())
}

/// A shared 红果短剧 message wraps the drama title in 《…》 and pads it with a
/// URL and promo copy. When the pasted query is such a share blob, search for
/// the title inside the brackets instead of the whole message.
fn extract_share_title(query: &str) -> Option<&str> {
    let start = query.find('《')?;
    let rest = &query[start + '《'.len_utf8()..];
    let end = rest.find('》')?;
    let title = rest[..end].trim();
    (!title.is_empty()).then_some(title)
}

/// Decode a JSON or urlencoded pick body, applying the same validation the TV
/// relies on before it navigates anywhere.
fn parse_pick(headers: &HeaderMap, body: &[u8]) -> Option<PhonePick> {
    let is_json = headers
        .get(axum::http::header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value.contains("application/json"));
    let mut series_id = None;
    let mut title = None;
    let mut first_episode_id = None;
    if is_json {
        let value: serde_json::Value = serde_json::from_slice(body).ok()?;
        let field = |name: &str| value.get(name).and_then(|v| v.as_str()).map(str::to_string);
        series_id = field("series_id");
        title = field("title");
        first_episode_id = field("first_episode_id");
    } else {
        for (name, value) in parse_fields(body) {
            match name.as_str() {
                "series_id" => series_id = Some(value),
                "title" => title = Some(value),
                "first_episode_id" => first_episode_id = Some(value),
                _ => {}
            }
        }
    }
    let series_id = series_id?;
    if !valid_id(&series_id) {
        return None;
    }
    let title = title.unwrap_or_default();
    let title_chars = title.chars().count();
    if !(1..=MAX_QUERY_CHARS).contains(&title_chars) || title.chars().any(char::is_control) {
        return None;
    }
    let first_episode_id = first_episode_id.unwrap_or_default();
    if !first_episode_id.is_empty() && !valid_id(&first_episode_id) {
        return None;
    }
    Some(PhonePick {
        series_id,
        title,
        first_episode_id,
    })
}

/// Vendor ids are plain ASCII slug tokens; anything else is refused.
fn valid_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_ID_CHARS
        && value
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || ch == '_' || ch == '-')
}

/// Split a urlencoded body into decoded `name`/`value` pairs.
fn parse_fields(body: &[u8]) -> Vec<(String, String)> {
    let Ok(text) = std::str::from_utf8(body) else {
        return Vec::new();
    };
    text.split('&')
        .filter_map(|pair| {
            let (name, value) = pair.split_once('=')?;
            Some((percent_decode(name), percent_decode(value)))
        })
        .collect()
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

#[cfg(test)]
mod tests {
    use super::*;

    fn image(size: usize) -> Arc<Image> {
        Arc::new(Image {
            bytes: vec![b'x'; size],
            content_type: "image/jpeg".to_string(),
        })
    }

    #[test]
    fn cover_cache_evicts_oldest_above_the_cap() {
        let mut cache = CoverCache::default();
        let four_mib = 4 * 1024 * 1024;
        cache.put("a".to_string(), image(four_mib));
        cache.put("b".to_string(), image(four_mib));
        assert_eq!(2, cache.entries.len());
        cache.put("c".to_string(), image(four_mib));
        assert_eq!(2, cache.entries.len(), "oldest entry is evicted");
        assert!(cache.get("a").is_none());
        assert!(cache.get("b").is_some());
        assert!(cache.get("c").is_some());
        assert!(cache.bytes <= COVER_CACHE_BYTES);
    }

    #[test]
    fn parse_query_keeps_plain_keywords() {
        assert_eq!(
            Some("重生".to_string()),
            parse_query("query=%E9%87%8D%E7%94%9F".as_bytes())
        );
    }

    #[test]
    fn parse_query_extracts_title_from_a_shared_link() {
        let share = "漫剧《我重生五八年：带上家人过好日子》 - 免费好剧，尽在红果\n点击链接打开👉https://novelquickapp.com/s/zbJWauKWupo/\n复制本条消息后，打开「红果短剧App」后免费看全集~";
        let body = format!("query={}", urlencoding::encode(share));
        assert_eq!(
            Some("我重生五八年：带上家人过好日子".to_string()),
            parse_query(body.as_bytes())
        );
    }

    #[test]
    fn extract_share_title_ignores_brainless_text() {
        assert_eq!(None, extract_share_title("just a keyword"));
        assert_eq!(None, extract_share_title("《》"));
        assert_eq!(Some("剧名"), extract_share_title("看《剧名》https://x"));
    }

    const COVER_URL: &str = "https://cdn.example/a.jpg?x=1";

    fn ready_results(seq: u32) -> PhoneResults {
        PhoneResults {
            seq,
            query: "重生".to_string(),
            state: PhoneResultsState::Ready,
            error: None,
            items: vec![PhoneResultItem {
                series_id: "s1".to_string(),
                title: "剧一".to_string(),
                cover_url: COVER_URL.to_string(),
                episode_count: 3,
                first_episode_id: "e1".to_string(),
            }],
            rendered: None,
        }
    }

    fn test_state(results: Arc<RwLock<PhoneResults>>, seq: u32) -> PhoneState {
        let (queries, _) = broadcast::channel(QUERY_CHANNEL);
        let (picks, _) = broadcast::channel(PICK_CHANNEL);
        PhoneState {
            token: STATIC_TOKEN.to_string(),
            origin: "http://192.168.1.2:18765".to_string(),
            queries,
            picks,
            results,
            seq: Arc::new(AtomicU32::new(seq)),
            covers: Arc::new(Mutex::new(CoverCache::default())),
            client: reqwest::Client::new(),
        }
    }

    fn test_session(state: &PhoneState) -> PhoneInputSession {
        PhoneInputSession {
            url: format!("{}/{}", state.origin, state.token),
            token: state.token.clone(),
            port: 18765,
            origin: state.origin.clone(),
            queries: state.queries.clone(),
            picks: state.picks.clone(),
            results: Arc::clone(&state.results),
            seq: Arc::clone(&state.seq),
            covers: Arc::clone(&state.covers),
            stop: None,
            task: None,
        }
    }

    async fn poll_results(state: &PhoneState) -> (StatusCode, Option<String>, Vec<u8>) {
        let response = results(Path(STATIC_TOKEN.to_string()), State(state.clone())).await;
        let status = response.status();
        let content_type = response
            .headers()
            .get(axum::http::header::CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .map(str::to_string);
        let body = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .expect("read results body")
            .to_vec();
        (status, content_type, body)
    }

    /// The rendered cache must serve the stored body verbatim, and the body it
    /// stores must be the same JSON `axum::Json` used to produce.
    #[tokio::test]
    async fn results_renders_once_and_serves_the_cached_body() {
        let state = test_state(Arc::new(RwLock::new(ready_results(7))), 7);

        let (status, content_type, first) = poll_results(&state).await;
        assert_eq!(StatusCode::OK, status);
        assert_eq!(Some("application/json".to_string()), content_type);
        let expected = serde_json::to_vec(&serde_json::json!({
            "seq": 7,
            "query": "重生",
            "state": "ready",
            "error": null,
            "items": [{
                "series_id": "s1",
                "title": "剧一",
                "cover": format!(
                    "/{}/cover?u={}",
                    STATIC_TOKEN,
                    urlencoding::encode(COVER_URL)
                ),
                "episode_count": 3,
                "first_episode_id": "e1",
            }],
        }))
        .unwrap();
        assert_eq!(expected, first, "byte-identical to axum::Json's body");
        assert!(
            state.results.read().await.rendered.is_some(),
            "the first poll caches its render"
        );

        // A probe body proves the next poll returns the cache untouched rather
        // than re-serialising the snapshot.
        state.results.write().await.rendered = Some(Bytes::from_static(b"{\"cached\":true}"));
        let (status, _, second) = poll_results(&state).await;
        assert_eq!(StatusCode::OK, status);
        assert_eq!(b"{\"cached\":true}".to_vec(), second);
    }

    /// `publish_results` is how new items reach the page: it must drop the
    /// cached render so the next poll reflects them.
    #[tokio::test]
    async fn publish_results_invalidates_the_rendered_body() {
        let state = test_state(Arc::new(RwLock::new(ready_results(7))), 7);
        let session = test_session(&state);

        let (_, _, first) = poll_results(&state).await;
        assert!(state.results.read().await.rendered.is_some());

        let published = PhoneResultItem {
            series_id: "s2".to_string(),
            title: "剧二".to_string(),
            cover_url: "https://cdn.example/b.jpg".to_string(),
            episode_count: 1,
            first_episode_id: "e2".to_string(),
        };
        assert!(session.publish_results(7, vec![published], None).await);
        assert!(
            state.results.read().await.rendered.is_none(),
            "a published snapshot drops the old body"
        );

        let (_, _, second) = poll_results(&state).await;
        assert_ne!(first, second, "the new snapshot changes the body");
        assert!(String::from_utf8_lossy(&second).contains("\"s2\""));
        let (_, _, third) = poll_results(&state).await;
        assert_eq!(second, third, "the new body is cached too");
    }

    /// A new search replaces the snapshot, so the idle/loading body cannot be
    /// the previous search's rendered results.
    #[tokio::test]
    async fn submit_invalidates_the_rendered_body() {
        let state = test_state(Arc::new(RwLock::new(ready_results(7))), 7);
        let (_, _, _) = poll_results(&state).await;
        assert!(state.results.read().await.rendered.is_some());

        let response = submit(
            Path(STATIC_TOKEN.to_string()),
            State(state.clone()),
            HeaderMap::new(),
            Bytes::from_static(b"query=%E9%87%8D%E7%94%9F"),
        )
        .await;
        assert_eq!(StatusCode::OK, response.status());

        let snapshot = state.results.read().await;
        assert_eq!(8, snapshot.seq);
        assert_eq!(PhoneResultsState::Loading, snapshot.state);
        assert!(snapshot.rendered.is_none());
    }
}
