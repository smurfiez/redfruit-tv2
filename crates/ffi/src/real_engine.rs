// SPDX-License-Identifier: GPL-3.0-only
//! `EngineApi` implementation backed by `redfruit_engine`.
//!
//! Only operations the engine can serve end-to-end today are wired: catalog
//! fetch+parse, detail, related, producer, stream resolution, QR login and
//! diagnostics. Everything else fails with an explicit "not wired" error rather
//! than returning fabricated or empty data.

use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::io::Write;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, RwLock};

use anyhow::{bail, Context};
use flate2::write::GzEncoder;
use flate2::Compression;
use redfruit_engine::catalog::home::{
    categories_from, cell_flow_from, discover_page, filtered_discover_page, home_cell_feed,
    CellFlow, CELL_CHANGE_PATH, TAB_PATH,
};
use redfruit_engine::catalog::ranking::{rank_selector_from, rank_session_from, ranking_page};
use redfruit_engine::catalog::search::{prioritize, search_page, SearchKind};
use redfruit_engine::catalog::suggest::suggest_from;
use redfruit_engine::catalog::vendor;
use redfruit_engine::catalog::{detail_merge, home_feed, CatalogHosts};
use redfruit_engine::crypto::media_crypto::{decrypt, prepare, Prepared};
use redfruit_engine::crypto::VIDEO_UA;
use redfruit_engine::error::EngineError;
use redfruit_engine::http::{
    build_http_client, build_media_http_client, HttpClient, REQUEST_TIMEOUT_MS,
};
use redfruit_engine::identity::device::{
    parse as parse_registered, DeviceIdentity, DeviceStore, MemoryDeviceStore, Registered,
};
use redfruit_engine::identity::session::PlaybackDeviceSession;
use redfruit_engine::local_srv::image_proxy::{ImageCache, COVER_CACHE_DIR_NAME};
use redfruit_engine::local_srv::stream_proxy::{RANGE_CHUNK, STREAM_REFERER};
use redfruit_engine::local_srv::video_cache::{
    CachedVideoMeta, VideoCache, MAX_CACHED_VIDEO_BYTES,
};
use redfruit_engine::local_srv::{StreamSlots, StreamState};
use redfruit_engine::playback::endpoint::{Endpoints, PRIMARY_MODEL_HOST};
use redfruit_engine::playback::{
    marked_label, select as select_rendition, DeviceCodecProfile, PlaybackResolver, Rendition,
};
use redfruit_engine::scope::RequestScope;
use redfruit_engine::social::account::{
    favorites as parse_favorites, history as parse_history, reservations as parse_reservations,
    QrLogin, QrStatus,
};
use redfruit_engine::social::comments::{
    app_comments, timed_danmaku, COMMENTAPI_DEVICE_ID, COMMENTAPI_HOST, COMMENTAPI_IID,
};

use crate::local::{stream_server, ImageProxy, PhoneInput, Server};

use crate::dto::*;
use crate::engine::{BoxFuture, EngineApi};

/// Parsed account credentials. This deliberately has no `Debug` implementation:
/// the cookie is a session secret and must never appear in diagnostics.
#[derive(serde::Deserialize)]
struct CloudCredentials {
    cookie: String,
    #[serde(rename = "deviceId", default)]
    device_id: String,
    #[serde(rename = "installId", default)]
    install_id: String,
    #[serde(default)]
    device: BTreeMap<String, String>,
}

impl CloudCredentials {
    fn parse(credentials_json: &str) -> anyhow::Result<Self> {
        let trimmed = credentials_json.trim();
        let credentials = if trimmed.starts_with('{') {
            serde_json::from_str::<Self>(trimmed).ok()
        } else if trimmed.contains('=') {
            Some(Self {
                cookie: trimmed.to_string(),
                device_id: String::new(),
                install_id: String::new(),
                device: BTreeMap::new(),
            })
        } else {
            None
        };
        match credentials {
            Some(credentials) if !credentials.cookie.trim().is_empty() => Ok(credentials),
            _ => bail!("account credentials carry no cookie — sign in again"),
        }
    }

    fn to_json(&self) -> String {
        serde_json::json!({
            "cookie": self.cookie,
            "deviceId": self.device_id,
            "installId": self.install_id,
            "device": self.device,
        })
        .to_string()
    }

    fn overlay(&self, mut device: BTreeMap<String, String>) -> BTreeMap<String, String> {
        device.extend(
            self.device
                .iter()
                .map(|(key, value)| (key.clone(), value.clone())),
        );
        if !self.device_id.is_empty() {
            device.insert("device_id".into(), self.device_id.clone());
        }
        if !self.install_id.is_empty() {
            device.insert("install_id".into(), self.install_id.clone());
            device.insert("iid".into(), self.install_id.clone());
        }
        device
    }
}

fn cloud_string(value: &serde_json::Value, keys: &[&str]) -> String {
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

fn parse_cloud_profile(body: &str) -> anyhow::Result<redfruit_engine::social::account::AccountProfile> {
    let value: serde_json::Value = serde_json::from_str(body)?;
    let data = value.get("data").unwrap_or(&value);
    let user_id = cloud_string(data, &["user_id", "user_id_str"]);
    let biz_user_id = cloud_string(data, &["biz_user_id"]);
    let name = cloud_string(data, &["user_name", "screen_name", "name", "nickname"]);
    let avatar_url = cloud_string(data, &["avatar_url", "avatar"]);
    Ok(redfruit_engine::social::account::AccountProfile {
        user_id,
        biz_user_id,
        name,
        avatar_url,
    })
}

fn normalize_cloud_array(body: &str, paths: &[&[&str]]) -> anyhow::Result<String> {
    let mut value: serde_json::Value = serde_json::from_str(body)?;
    let rows = paths.iter().find_map(|path| {
        let mut cursor = &value;
        for key in *path {
            cursor = cursor.get(*key)?;
        }
        cursor.as_array().cloned()
    });
    // No known shape: leave the body untouched so the parser can still try
    // every fallback instead of being handed a synthetic empty list.
    let Some(rows) = rows else {
        return Ok(value.to_string());
    };
    let data = value
        .get_mut("data")
        .and_then(|value| value.as_object_mut());
    match data {
        Some(data) => {
            data.insert("list".into(), serde_json::Value::Array(rows));
        }
        None => {
            value["data"] = serde_json::json!({ "list": rows });
        }
    }
    Ok(value.to_string())
}

fn normalize_cloud_favorites(body: &str) -> anyhow::Result<String> {
    normalize_cloud_array(
        body,
        &[&["data", "video_shelf_info"], &["video_shelf_info"]],
    )
}

fn normalize_cloud_history(body: &str) -> anyhow::Result<String> {
    normalize_cloud_array(
        body,
        &[
            &["video_data"],
            &["data", "video_data"],
            &["data", "data", "video_data"],
        ],
    )
}

fn normalize_cloud_reservations(body: &str) -> anyhow::Result<String> {
    normalize_cloud_array(body, &[&["data", "subscribe_items"]])
}

/// First header probe for a rendition: `ftyp` plus the `moov` of most sources.
const HEADER_PROBE_START: u64 = 256 * 1024;
/// Ceiling for the header probe. A `moov` beyond this is treated as unplayable
/// rather than buffered, so the stream proxy never holds a whole file.
const HEADER_PROBE_LIMIT: u64 = 4 * 1024 * 1024;

/// One decrypted playback served from loopback.
struct ActiveStream {
    token: String,
    url: String,
    quality: String,
}

/// A prewarmed rendition held off the active [`StreamSlots`] until promoted,
/// so keeping both adjacent Home dramas warm never evicts the active slot.
struct PrewarmedStream {
    state: StreamState,
    quality: String,
}

/// Full playback-quality identity of one episode stream. Two streams are the
/// same bytes only when the episode and every decoding knob agree, so the
/// prewarm registry, the preload bookkeeping and the disk cache key all key on
/// this tuple instead of the bare video id.
#[derive(Clone, Debug, PartialEq, Eq)]
struct StreamCacheKey {
    video_id: String,
    max_quality: i32,
    supports_hevc: bool,
    max_height: u32,
}

impl StreamCacheKey {
    fn new(video_id: String, max_quality: i32, supports_hevc: bool, max_height: u32) -> Self {
        Self {
            video_id,
            max_quality,
            supports_hevc,
            max_height: requested_height(max_quality, max_height),
        }
    }

    /// The sha256 file key under `<cache_dir>/video_cache/`.
    fn disk_key(&self) -> String {
        VideoCache::key(
            &self.video_id,
            self.max_quality,
            self.supports_hevc,
            self.max_height,
        )
    }
}

/// One running background preload task and its cancellation flag.
///
/// `keys` covers the whole wave a batch preload downloads, so starting
/// playback for any wave member keeps the task running instead of killing the
/// siblings' downloads.
struct ActivePreload {
    keys: Vec<StreamCacheKey>,
    cancel: Arc<AtomicBool>,
    task: tokio::task::JoinHandle<()>,
}

/// One resolved rendition ladder plus the instant it was fetched.
struct CachedLadder {
    ladder: redfruit_engine::playback::StreamLadder,
    at: std::time::Instant,
}

/// One series detail response plus the instant it was fetched.
struct CachedDetail {
    detail: SeriesDetailDto,
    at: std::time::Instant,
}

/// One ranking boards response plus the instant it was fetched.
struct CachedRankingBoards {
    selector: RankSelectorDto,
    at: std::time::Instant,
}

/// One selector-filtered discover page plus the instant it was fetched.
struct CachedDiscoverPage {
    page: DiscoverFilteredPageDto,
    at: std::time::Instant,
}

/// Ranking continuation state as it stood immediately after a cached page was
/// fetched, so a later page resumes with the exact offset/session/seen ids.
#[derive(Clone)]
struct RankCursorSnapshot {
    next_offset: i64,
    session_id: String,
    seen: Vec<String>,
}

/// One ranking page plus the cursor state that produced its successor.
struct CachedRankingPage {
    page: CatalogPageDto,
    cursor_after: RankCursorSnapshot,
    at: std::time::Instant,
}

/// Reuse a resolved ladder for this long. Home preview → player and the
/// player's next-episode prewarm both land inside it.
const LADDER_TTL: std::time::Duration = std::time::Duration::from_secs(300);
/// Bound the ladder cache so a long session cannot grow it without limit.
const LADDER_CACHE_LIMIT: usize = 24;

/// Reuse a series detail response for this long across detail/player transitions.
const DETAIL_TTL: std::time::Duration = std::time::Duration::from_secs(300);
/// Bound the detail cache so browsing many titles stays bounded in memory.
const DETAIL_CACHE_LIMIT: usize = 32;

/// Reuse ranking board metadata for this long.
const RANKING_BOARDS_TTL: std::time::Duration = std::time::Duration::from_secs(600);
const RANKING_BOARDS_CACHE_LIMIT: usize = 16;

/// Reuse a filtered discover page for this long; a pull-to-refresh bypasses it.
const DISCOVER_TTL: std::time::Duration = std::time::Duration::from_secs(300);
const DISCOVER_CACHE_LIMIT: usize = 48;

/// Reuse a ranking page (and its continuation cursor) for this long.
const RANKING_PAGE_TTL: std::time::Duration = std::time::Duration::from_secs(300);
const RANKING_PAGE_CACHE_LIMIT: usize = 40;

const PREWARM_LIMIT: usize = 2;

/// The live engine wrapped in its shared `Arc`, registered by
/// [`RealEngine::new_shared`].
///
/// The preload task outlives the caller's future, so it needs an owned handle
/// onto the engine instead of a borrow; `new_shared` hands it out here.
static SHARED_ENGINE: std::sync::OnceLock<Arc<RealEngine>> = std::sync::OnceLock::new();

/// The live engine: one HTTP client, one upstream base and the cached device id.
pub struct RealEngine {
    client: HttpClient,
    /// CDN client for header probes: follows edge redirects (302s) the signed
    /// `client` must not, with CDN headers and a bounded request timeout.
    media_client: HttpClient,
    base: String,
    model_host: String,
    passport_base: String,
    device_base: String,
    cache_dir: RwLock<String>,
    device: RwLock<BTreeMap<String, String>>,
    image: tokio::sync::Mutex<Option<Arc<ImageProxy>>>,
    /// One loopback stream server for the whole engine; see [`StreamSlots`].
    stream_listener: tokio::sync::Mutex<Option<Arc<Server>>>,
    /// The max-2 slot registry behind `/stream/{token}`.
    slots: StreamSlots,
    streams: tokio::sync::Mutex<BTreeMap<String, ActiveStream>>,
    prewarmed: tokio::sync::Mutex<VecDeque<(StreamCacheKey, PrewarmedStream)>>,
    /// The running background preload, if any (one task at a time).
    active_preload: tokio::sync::Mutex<Option<ActivePreload>>,
    /// Ring buffer of preload/start lifecycle events surfaced through
    /// diagnostics; release builds drop stderr, so this is the only way to
    /// see on-device why a preload did not land.
    preload_events: tokio::sync::Mutex<VecDeque<String>>,
    /// Persistent CDN client so connections are reused across preload chunks
    /// (default redirect policy + 15 s connect timeout).
    stream_client: reqwest::Client,
    /// Resolved ladders, keyed by episode id, reused instead of re-asking the
    /// vendor (whose playback-model endpoint throttles per client).
    stream_models: tokio::sync::Mutex<BTreeMap<String, CachedLadder>>,
    /// Cached series details, keyed by `series_id`.
    detail_cache: tokio::sync::Mutex<BTreeMap<String, CachedDetail>>,
    /// Cached ranking board selectors, keyed by `outer`.
    ranking_boards_cache: tokio::sync::Mutex<BTreeMap<String, CachedRankingBoards>>,
    /// Cached filtered discover pages, keyed by canonical selection+page+cursor.
    discover_cache: tokio::sync::Mutex<BTreeMap<String, CachedDiscoverPage>>,
    /// Cached ranking pages, keyed by `(board, sub_board, page)`.
    ranking_pages_cache: tokio::sync::Mutex<BTreeMap<(String, String, i32), CachedRankingPage>>,
    /// Global gate on the vendor's model endpoints: it protects the vendor's
    /// per-client rate window, so at most one model request is in flight
    /// process-wide. Deliberately not keyed per episode (that would let two
    /// episodes double the spend); concurrent callers for the *same* episode
    /// additionally share one request via the `cached_ladder` re-check.
    resolve_gate: tokio::sync::Mutex<()>,
    playback: tokio::sync::Mutex<Option<Arc<PlaybackDeviceSession>>>,
    phone: tokio::sync::Mutex<Option<PhoneInput>>,
    /// Cookie jar, CSRF token and expiry for the single active QR login.
    qr_login: tokio::sync::Mutex<Option<QrLogin>>,
    /// Continuation context of the current feed (`RecommendationFeed.cellFlow`).
    feed_flow: tokio::sync::Mutex<Option<CellFlow>>,
    /// Vendor paging state: cards delivered so far and the ids to filter out.
    feed_cursor: tokio::sync::Mutex<FeedCursor>,
    /// `install_id` / `ttreq` / `store-region` cookie string from registration.
    catalog_cookie: RwLock<String>,
    /// Anonymous guest identity the search endpoints validate, registered lazily.
    guest: tokio::sync::Mutex<Option<BTreeMap<String, String>>>,
    /// Ranking continuation state: offset, session id and delivered ids so
    /// page 2+ resumes the same board instead of restarting it.
    rank_cursor: tokio::sync::Mutex<RankCursor>,
    /// Search continuation state for the current query (`next_offset`,
    /// `search_id`, `passback`).
    search_cursor: tokio::sync::Mutex<SearchCursor>,
}

/// Paging state for the single-column feed.
#[derive(Default)]
struct FeedCursor {
    offset: i64,
    seen: Vec<String>,
    /// Ids delivered since launch, bounded, that survive a page-1 refresh so
    /// the chained `cell/change/v1` can filter them out (`filter_ids`).
    recent_seen: VecDeque<String>,
}

/// Home refreshes keep this many recent ids for the `filter_ids` ask.
const RECENT_SEEN_LIMIT: usize = 60;

/// Ranking continuation state (`RankPageState`).
#[derive(Default)]
struct RankCursor {
    board: String,
    sub_board: String,
    next_offset: i64,
    session_id: String,
    seen: Vec<String>,
}

/// Search continuation state (`SearchSession`).
#[derive(Default)]
struct SearchCursor {
    query: String,
    next_offset: i64,
    search_id: String,
    passback: String,
}

impl std::fmt::Debug for RealEngine {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RealEngine")
            .field("base", &self.base)
            .field("model_host", &self.model_host)
            .field("passport_base", &self.passport_base)
            .finish_non_exhaustive()
    }
}

impl RealEngine {
    /// Build the engine. Never touches the network; `init` only records state.
    pub fn new() -> anyhow::Result<Self> {
        let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(engine_error_to_anyhow)?;
        let media_client =
            build_media_http_client(REQUEST_TIMEOUT_MS).map_err(engine_error_to_anyhow)?;
        let stream_client = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::default())
            .connect_timeout(std::time::Duration::from_secs(15))
            .build()
            .map_err(|error| anyhow::anyhow!("stream client: {error}"))?;
        let base = std::env::var("REDFRUIT_API_BASE")
            .unwrap_or_else(|_| format!("https://{PRIMARY_MODEL_HOST}"));
        let model_host = std::env::var("REDFRUIT_MODEL_BASE")
            .unwrap_or_else(|_| "reading.snssdk.com".to_string());
        let passport_base = std::env::var("REDFRUIT_PASSPORT_BASE")
            .unwrap_or_else(|_| redfruit_engine::social::account::PASSPORT_BASE.to_string());
        let device_base = std::env::var("REDFRUIT_DEVICE_BASE")
            .unwrap_or_else(|_| redfruit_engine::identity::device::url());
        Ok(Self {
            client,
            media_client,
            base,
            model_host,
            passport_base,
            device_base,
            cache_dir: RwLock::new(String::new()),
            device: RwLock::new(redfruit_engine::identity::device::default_device()),
            image: tokio::sync::Mutex::new(None),
            stream_listener: tokio::sync::Mutex::new(None),
            slots: StreamSlots::new(),
            streams: tokio::sync::Mutex::new(BTreeMap::new()),
            prewarmed: tokio::sync::Mutex::new(VecDeque::new()),
            active_preload: tokio::sync::Mutex::new(None),
            preload_events: tokio::sync::Mutex::new(VecDeque::new()),
            stream_client,
            stream_models: tokio::sync::Mutex::new(BTreeMap::new()),
            detail_cache: tokio::sync::Mutex::new(BTreeMap::new()),
            ranking_boards_cache: tokio::sync::Mutex::new(BTreeMap::new()),
            discover_cache: tokio::sync::Mutex::new(BTreeMap::new()),
            ranking_pages_cache: tokio::sync::Mutex::new(BTreeMap::new()),
            resolve_gate: tokio::sync::Mutex::new(()),
            playback: tokio::sync::Mutex::new(None),
            phone: tokio::sync::Mutex::new(None),
            qr_login: tokio::sync::Mutex::new(None),
            feed_flow: tokio::sync::Mutex::new(None),
            feed_cursor: tokio::sync::Mutex::new(FeedCursor::default()),
            catalog_cookie: RwLock::new(String::new()),
            guest: tokio::sync::Mutex::new(None),
            rank_cursor: tokio::sync::Mutex::new(RankCursor::default()),
            search_cursor: tokio::sync::Mutex::new(SearchCursor::default()),
        })
    }

    /// Build the engine and register it as the shared handle ([`SHARED_ENGINE`])
    /// the preload task needs: the task outlives the caller's future, so it
    /// cannot borrow the engine and must own an `Arc` instead.
    pub fn new_shared() -> anyhow::Result<Arc<Self>> {
        let engine = Arc::new(Self::new()?);
        let _ = SHARED_ENGINE.set(Arc::clone(&engine));
        Ok(engine)
    }

    /// The shared handle registered by [`RealEngine::new_shared`].
    fn shared() -> Option<Arc<Self>> {
        SHARED_ENGINE.get().cloned()
    }

    /// Upstream API base, re-read each call so a test or a proxy can point it
    /// at a local server without rebuilding the engine.
    fn api_base(&self) -> String {
        std::env::var("REDFRUIT_API_BASE").unwrap_or_else(|_| self.base.clone())
    }

    fn model_base(&self) -> String {
        std::env::var("REDFRUIT_MODEL_BASE").unwrap_or_else(|_| self.model_host.clone())
    }

    fn passport_base(&self) -> String {
        std::env::var("REDFRUIT_PASSPORT_BASE").unwrap_or_else(|_| self.passport_base.clone())
    }

    fn device_url(&self) -> String {
        std::env::var("REDFRUIT_DEVICE_BASE").unwrap_or_else(|_| self.device_base.clone())
    }

    /// Catalog host rotation, or the single override host when
    /// `REDFRUIT_API_BASE` is set (tests point it at a local wiremock server).
    fn catalog_hosts(&self) -> CatalogHosts {
        let override_base = std::env::var("REDFRUIT_API_BASE")
            .ok()
            .filter(|base| !base.is_empty());
        match override_base {
            Some(base) => CatalogHosts::new(vec![base.trim_end_matches('/').to_string()])
                .expect("a single override host is never empty"),
            None => CatalogHosts::feed(),
        }
    }

    /// Signed catalog GET, shared by detail / search / related / ranking /
    /// producer / suggest.
    ///
    /// These endpoints answer a blank `200` to an unsigned request, so the query
    /// is signed by [`vendor::signer`] and the headers come back from
    /// [`vendor::signed_get`].
    async fn signed_get_text(
        &self,
        path: &str,
        values: &[(&str, String)],
    ) -> anyhow::Result<String> {
        let device: Vec<(String, String)> = self
            .device_snapshot()
            .into_iter()
            .collect::<Vec<(String, String)>>();
        let base = format!("{}{}", self.api_base().trim_end_matches('/'), path);
        // `Signer` is `!Send`, so it must not live across the await: sign into
        // owned values, drop it, then make the request.
        let (url, headers) = {
            let signer = vendor::signer(&device);
            vendor::signed_get(&signer, &base, values, &device)
        };
        let fetch = RequestScope::foreground()
            .sign_and_fetch_with(&self.client, &url, None, &headers)
            .await
            .map_err(engine_error_to_anyhow)?;
        if fetch.text.trim().is_empty() {
            return Err(engine_error_to_anyhow(EngineError::EmptyResponse));
        }
        Ok(fetch.text)
    }

    /// Sign and GET an already-complete parameter list.
    ///
    /// `device` must carry the identity (`device_id` / `iid` / `cdid`) when the
    /// endpoint validates it — search is the strict one.
    async fn signed_get_pairs(
        &self,
        path: &str,
        pairs: &[(String, String)],
        device: &BTreeMap<String, String>,
    ) -> anyhow::Result<String> {
        let device: Vec<(String, String)> =
            device.iter().map(|(k, v)| (k.clone(), v.clone())).collect();
        let base = format!("{}{}", self.api_base().trim_end_matches('/'), path);
        let (url, headers) = {
            let signer = vendor::signer(&device);
            vendor::signed_get_pairs(&signer, &base, pairs, &device)
        };
        let fetch = RequestScope::foreground()
            .sign_and_fetch_with(&self.client, &url, None, &headers)
            .await
            .map_err(engine_error_to_anyhow)?;
        if fetch.text.trim().is_empty() {
            return Err(engine_error_to_anyhow(EngineError::EmptyResponse));
        }
        Ok(fetch.text)
    }

    /// Sign and POST a catalog body (the player's `video_detail` read).
    async fn signed_post_text(
        &self,
        path: &str,
        pairs: &[(String, String)],
        body: &str,
        device: &BTreeMap<String, String>,
    ) -> anyhow::Result<String> {
        let device: Vec<(String, String)> =
            device.iter().map(|(k, v)| (k.clone(), v.clone())).collect();
        let base = format!("{}{}", self.api_base().trim_end_matches('/'), path);
        let (url, headers) = {
            let signer = vendor::signer(&device);
            vendor::signed_post(&signer, &base, pairs, body, &device)
        };
        let fetch = RequestScope::foreground()
            .sign_and_fetch_with(&self.client, &url, Some(body), &headers)
            .await
            .map_err(engine_error_to_anyhow)?;
        if fetch.text.trim().is_empty() {
            return Err(engine_error_to_anyhow(EngineError::EmptyResponse));
        }
        Ok(fetch.text)
    }

    /// The guest identity search/suggest require, registering once on first use.
    async fn ensure_guest(&self) -> anyhow::Result<BTreeMap<String, String>> {
        let mut slot = self.guest.lock().await;
        if let Some(existing) = slot.as_ref() {
            return Ok(existing.clone());
        }
        let registered = redfruit_engine::identity::register::register_new_with_at(
            &self.client,
            &self.device_url(),
        )
        .await
        .map_err(engine_error_to_anyhow)?;
        let mut map = BTreeMap::new();
        map.insert(
            "device_id".to_string(),
            registered.registered.device_id.clone(),
        );
        map.insert("iid".to_string(), registered.registered.install_id.clone());
        map.insert("cdid".to_string(), registered.identity.cdid.clone());
        map.insert("openudid".to_string(), registered.identity.openudid.clone());
        let cookie = registered
            .registered
            .cookies
            .iter()
            .filter(|(name, _)| {
                matches!(
                    name.as_str(),
                    "install_id" | "ttreq" | "store-region" | "store-region-src"
                )
            })
            .map(|(name, value)| format!("{name}={value}"))
            .collect::<Vec<_>>()
            .join("; ");
        if !cookie.is_empty() {
            *self.catalog_cookie.write().expect("cookie lock") = cookie;
        }
        *slot = Some(map.clone());
        Ok(map)
    }

    fn device_snapshot(&self) -> BTreeMap<String, String> {
        self.device.read().expect("device lock").clone()
    }

    /// The registered identity the home feed may attach (`ContentRepository`
    /// carries the registered device on its catalog calls).
    ///
    /// Offline tests point `REDFRUIT_API_BASE` at a local mock, so they stay
    /// anonymous instead of touching the live device-registration server. On a
    /// live run a persisted registration wins; otherwise the guest flow
    /// registers once, and a transient registration failure degrades to an
    /// anonymous request — never to the vendor placeholder pair, which upstream
    /// answers with `110 ILLEGAL_ACCESS`.
    async fn registered_catalog_identity(&self) -> BTreeMap<String, String> {
        if std::env::var("REDFRUIT_API_BASE")
            .map(|base| !base.trim().is_empty())
            .unwrap_or(false)
        {
            return BTreeMap::new();
        }
        if let Some(identity) = self.device_identity() {
            let mut map = BTreeMap::new();
            map.insert("device_id".to_string(), identity.device_id);
            map.insert("iid".to_string(), identity.install_id);
            map.insert("cdid".to_string(), identity.cdid);
            map.insert("openudid".to_string(), identity.openudid);
            return map;
        }
        self.ensure_guest().await.unwrap_or_default()
    }

    /// Headers layered on top of the catalog defaults: the registered cookie.
    ///
    /// The cookie jar equivalent of `MemoryCookies` — the vendor hands these out
    /// at registration and expects them echoed on content requests.
    fn catalog_extra_headers(&self) -> Vec<(String, String)> {
        let cookie = self.catalog_cookie.read().expect("cookie lock").clone();
        if cookie.is_empty() {
            Vec::new()
        } else {
            vec![("Cookie".to_string(), cookie)]
        }
    }

    fn device_id(&self) -> String {
        self.device
            .read()
            .expect("device lock")
            .get("device_id")
            .cloned()
            .unwrap_or_default()
    }

    fn install_id(&self) -> String {
        self.device
            .read()
            .expect("device lock")
            .get("install_id")
            .cloned()
            .unwrap_or_default()
    }

    /// The playback identity the current device map describes, if it is valid.
    fn device_identity(&self) -> Option<DeviceIdentity> {
        let device = self.device_snapshot();
        let identity = DeviceIdentity {
            device_id: device.get("device_id").cloned().unwrap_or_default(),
            install_id: device
                .get("install_id")
                .or_else(|| device.get("iid"))
                .cloned()
                .unwrap_or_default(),
            cdid: device.get("cdid").cloned().unwrap_or_default(),
            secret_key: device.get("secret_key").cloned().unwrap_or_default(),
            openudid: device.get("openudid").cloned().unwrap_or_default(),
            created_at_ms: now_ms().max(0) as u64,
        };
        let defaults = redfruit_engine::identity::device::default_device();
        let is_vendor_placeholder = defaults.get("device_id") == Some(&identity.device_id)
            && defaults.get("iid") == Some(&identity.install_id);
        // The compiled-in vendor pair is a signing fingerprint, not a registered
        // session. Seeding it skips registration and upstream answers empty 200s.
        (!is_vendor_placeholder && identity.is_valid()).then_some(identity)
    }

    /// The playback session for the current identity, built on first use.
    async fn playback_session(&self) -> Arc<PlaybackDeviceSession> {
        let mut slot = self.playback.lock().await;
        if let Some(session) = slot.as_ref() {
            return session.clone();
        }
        let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(self.device_identity()));
        let session = Arc::new(PlaybackDeviceSession::new(store, self.device_url()));
        *slot = Some(session.clone());
        session
    }

    /// Drop the cached session so the next resolve re-reads the identity map.
    async fn forget_playback_session(&self) {
        self.playback.lock().await.take();
    }

    /// Copy a freshly registered identity back into the device map so diagnostics
    /// and later registrations agree with what playback signed with.
    fn adopt_identity(&self, session: &PlaybackDeviceSession) {
        let Some(identity) = session.existing() else {
            return;
        };
        let mut device = self.device.write().expect("device lock");
        device.insert("device_id".into(), identity.device_id);
        device.insert("install_id".into(), identity.install_id.clone());
        device.insert("iid".into(), identity.install_id);
        if !identity.cdid.is_empty() {
            device.insert("cdid".into(), identity.cdid);
        }
    }
}

fn engine_error_to_anyhow(error: EngineError) -> anyhow::Error {
    anyhow::anyhow!(error)
}

/// A stored loopback listener is still serving when its port accepts a TCP
/// connection (a closed port refuses instantly on 127.0.0.1).
async fn listener_alive(url: &str) -> bool {
    let Ok(parsed) = reqwest::Url::parse(url) else {
        return false;
    };
    let Some(port) = parsed.port() else {
        return false;
    };
    tokio::time::timeout(
        std::time::Duration::from_millis(200),
        tokio::net::TcpStream::connect(("127.0.0.1", port)),
    )
    .await
    .map(|result| result.is_ok())
    .unwrap_or(false)
}

/// A probe failure wrapper carrying the human-readable reason (missing range
/// support, an HTTP error status, an unreachable source).
#[derive(Debug)]
struct ProbeFailure {
    message: String,
}

impl std::fmt::Display for ProbeFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for ProbeFailure {}

fn probe_failure(message: impl Into<String>) -> anyhow::Error {
    anyhow::Error::new(ProbeFailure {
        message: message.into(),
    })
}

fn to_card(dto: redfruit_engine::catalog::SeriesCard) -> SeriesCardDto {
    SeriesCardDto {
        id: dto.id,
        title: dto.title,
        cover_url: dto.cover_url,
        badge: dto.badge,
        tags: dto.tags,
        episode_count: dto.episode_count,
        score: if dto.score.is_empty() {
            None
        } else {
            Some(dto.score)
        },
        first_episode_id: Some(dto.first_episode_id).filter(|id| !id.is_empty()),
        synopsis: dto.synopsis,
        upcoming: dto.upcoming,
    }
}

fn to_page(dto: redfruit_engine::CatalogPage) -> CatalogPageDto {
    CatalogPageDto {
        items: dto.items.into_iter().map(to_card).collect(),
        page: dto.page,
        next_cursor: dto.next_cursor,
        has_more: dto.has_more,
    }
}

/// Merge the chained `cell/change/v1` cards ahead of the tab bootstrap, keeping
/// the first occurrence of every id so index 0 is always a fresh recommendation.
fn merge_leading(
    dynamic: Vec<redfruit_engine::catalog::SeriesCard>,
    bootstrap: Vec<redfruit_engine::catalog::SeriesCard>,
) -> Vec<redfruit_engine::catalog::SeriesCard> {
    let mut merged: Vec<redfruit_engine::catalog::SeriesCard> = Vec::new();
    for card in dynamic.into_iter().chain(bootstrap) {
        if !card.id.is_empty() && merged.iter().any(|seen| seen.id == card.id) {
            continue;
        }
        merged.push(card);
    }
    merged
}

/// Record the cards this page delivered: they join the per-board `seen` filter
/// and the bounded refresh ring (`RecommendationFeed` keeps its own history).
fn remember_delivered(slot: &mut FeedCursor, cards: &[redfruit_engine::catalog::SeriesCard]) {
    for card in cards {
        if card.id.is_empty() {
            continue;
        }
        if !slot.seen.contains(&card.id) {
            slot.seen.push(card.id.clone());
        }
        if !slot.recent_seen.iter().any(|seen| seen == &card.id) {
            slot.recent_seen.push_back(card.id.clone());
            while slot.recent_seen.len() > RECENT_SEEN_LIMIT {
                slot.recent_seen.pop_front();
            }
        }
    }
}

fn to_detail(dto: redfruit_engine::SeriesDetail) -> SeriesDetailDto {
    SeriesDetailDto {
        id: dto.id,
        title: dto.title,
        cover_url: dto.cover_url,
        description: dto.description,
        tags: dto.tags,
        status_label: dto.status_label,
        total_episodes: dto.total_episodes,
        producer: dto.producer.map(|p| ProducerInfoDto {
            id: p.id,
            name: p.name,
        }),
        upcoming: dto.upcoming,
        episodes: dto
            .episodes
            .into_iter()
            .map(|e| EpisodeRefDto {
                id: e.id,
                number: e.number,
                title: e.title,
                duration_ms: e.duration_ms,
            })
            .collect(),
    }
}

fn qr_state(status: QrStatus) -> QrStatusDto {
    match status {
        QrStatus::Pending => QrStatusDto {
            state: "pending".into(),
            credentials_json: None,
        },
        QrStatus::Scanned => QrStatusDto {
            state: "scanned".into(),
            credentials_json: None,
        },
        QrStatus::Expired => QrStatusDto {
            state: "expired".into(),
            credentials_json: None,
        },
        QrStatus::Rejected => QrStatusDto {
            state: "rejected".into(),
            credentials_json: None,
        },
        QrStatus::Authorized { credentials_json } => QrStatusDto {
            state: "authorized".into(),
            credentials_json: Some(credentials_json),
        },
    }
}

impl RealEngine {
    /// Loopback image proxy, started on first use under the cache dir.
    async fn image_proxy(&self) -> anyhow::Result<Arc<ImageProxy>> {
        let mut slot = self.image.lock().await;
        if let Some(proxy) = slot.as_ref() {
            return Ok(proxy.clone());
        }
        let proxy = Arc::new(ImageProxy::start(self.client.clone(), &self.cache_root()).await?);
        *slot = Some(proxy.clone());
        Ok(proxy)
    }

    /// The directory the image proxy caches under: `<cache_dir>/img_cache`
    /// (falling back to the temp dir when no cache dir was configured).
    fn image_cache_dir(&self) -> std::path::PathBuf {
        self.cache_root().join("img_cache")
    }

    /// Dedicated cover-image cache directory: `<cache_dir>/cover_cache/`.
    fn cover_cache_dir(&self) -> std::path::PathBuf {
        self.cache_root().join(COVER_CACHE_DIR_NAME)
    }

    /// Configured cache root, or the temp-dir fallback the proxy used before
    /// `init()` existed (`/data/local/tmp/redfruit-cache` on Android).
    fn cache_root(&self) -> std::path::PathBuf {
        let configured = self.cache_dir.read().expect("cache dir lock").clone();
        if configured.is_empty() {
            std::env::temp_dir().join("redfruit-cache")
        } else {
            std::path::PathBuf::from(configured)
        }
    }

    /// Directory the decrypted episode cache lives under.
    fn video_cache_dir(&self) -> std::path::PathBuf {
        self.cache_root().join("video_cache")
    }

    /// A handle onto the decrypted episode cache (cheap; opens nothing).
    /// Append one diagnostic event (bounded ring buffer, newest last).
    async fn record_event(&self, message: String) {
        const EVENT_LIMIT: usize = 24;
        let mut events = self.preload_events.lock().await;
        events.push_back(format!("[{}] {}", now_ms().max(0) as u64 / 1000, message));
        while events.len() > EVENT_LIMIT {
            events.pop_front();
        }
    }

    fn video_cache(&self) -> VideoCache {
        VideoCache::new(self.video_cache_dir())
    }

    /// Abort the running background preload (if any) and drop its tracking.
    ///
    /// The task itself removes its `.part` artifacts when it observes the
    /// flag; `abort()` covers the await points in between.
    async fn cancel_active_preload(&self) {
        if let Some(active) = self.active_preload.lock().await.take() {
            let ids = active
                .keys
                .iter()
                .map(|key| key.video_id.as_str())
                .collect::<Vec<_>>()
                .join(",");
            self.record_event(format!("preload CANCELLED ep={ids}"))
                .await;
            active.cancel.store(true, Ordering::SeqCst);
            active.task.abort();
        }
    }

    /// Cancel the running preload only when it does not cover this episode /
    /// quality: starting playback for a preloaded stream must keep filling
    /// the bytes ahead of the reader.
    async fn cancel_preload_if_different(&self, key: &StreamCacheKey) {
        let same = {
            let slot = self.active_preload.lock().await;
            slot.as_ref()
                .is_some_and(|active| active.keys.contains(key) && !active.task.is_finished())
        };
        if !same {
            self.cancel_active_preload().await;
        }
    }

    /// Park a header-only prewarm when the disk cache cannot be used at all
    /// (creation failed), so playback still gets its instant-start slot.
    ///
    /// `state` already carries the probed-working source URL as its primary,
    /// swapped when the rendition's backup URL won the probe.
    async fn park_header_only_prewarm(
        &self,
        key: StreamCacheKey,
        state: StreamState,
        quality: String,
    ) {
        let mut prewarmed = self.prewarmed.lock().await;
        if let Some(pos) = prewarmed.iter().position(|(entry, _)| entry == &key) {
            prewarmed.remove(pos);
        }
        prewarmed.push_back((key, PrewarmedStream { state, quality }));
        while prewarmed.len() > PREWARM_LIMIT {
            prewarmed.pop_front();
        }
    }

    /// The whole preload — setup (ladder → probe → writer → stream state) and
    /// the sequential chunk loop — running as the registered `active_preload`
    /// task.
    ///
    /// Running the setup inside the task is what makes cancellation cover the
    /// whole window: `cancel_active_preload` aborts this task at any await
    /// point (ladder request, probe, chunk fetch), so no CDN work outlives the
    /// cancel and a competing preload can never run a second setup beside it.
    async fn run_preload(self: Arc<Self>, key: StreamCacheKey, cancel: Arc<AtomicBool>) {
        let video_id = key.video_id.clone();
        let engine = Arc::clone(&self);
        if let Err(error) = engine.preload_task(key, Arc::clone(&cancel)).await {
            eprintln!("redfruit: preload of {video_id} failed quietly: {error:#}");
            self.record_event(format!("preload ERR ep={}: {error:#}", video_id))
                .await;
        }
        // Drop the slot entry if it is still ours, so a finished task never
        // blocks a later preload. (`Arc::ptr_eq` on the cancel flag identifies
        // this task's entry; a replacement entry carries a fresh flag.)
        let mut slot = self.active_preload.lock().await;
        if slot
            .as_ref()
            .is_some_and(|active| Arc::ptr_eq(&active.cancel, &cancel))
        {
            *slot = None;
        }
    }

    /// The whole batch preload — one download after another, each through the
    /// shared single-episode tail — running as the registered `active_preload`
    /// task, so cancellation covers every remaining wave member.
    async fn run_batch_preload(
        self: Arc<Self>,
        wave: Vec<(StreamCacheKey, redfruit_engine::playback::StreamLadder)>,
        cancel: Arc<AtomicBool>,
    ) {
        for (key, ladder) in wave {
            if cancel.load(Ordering::Acquire) {
                return;
            }
            let video_id = key.video_id.clone();
            if let Err(error) = self.download_prepared(key, ladder, &cancel).await {
                eprintln!("redfruit: batch preload of {video_id} failed quietly: {error:#}");
                self.record_event(format!("preload batch ERR ep={video_id}: {error:#}"))
                    .await;
            }
        }
        // Drop the slot entry if it is still ours, so a finished task never
        // blocks a later preload.
        let mut slot = self.active_preload.lock().await;
        if slot
            .as_ref()
            .is_some_and(|active| Arc::ptr_eq(&active.cancel, &cancel))
        {
            *slot = None;
        }
    }

    /// Resolve, probe and download one episode into the disk cache.
    ///
    /// Every failure is swallowed: a preload that cannot run must never
    /// surface as a player error (Dart already treats the call as
    /// "already downloading / queued"). A dropped [`ProgressiveWriter`]
    /// unlinks its `.part` artifacts, so abort paths need no explicit
    /// `writer.abort()` to stay clean.
    async fn preload_task(
        self: Arc<Self>,
        key: StreamCacheKey,
        cancel: Arc<AtomicBool>,
    ) -> anyhow::Result<()> {
        let speculative = self.device_identity().is_some();
        let profile = DeviceCodecProfile {
            supports_hevc: key.supports_hevc,
            max_height: key.max_height,
        };
        let ladder = match self
            .ladder(&key.video_id, profile, key.max_quality, speculative)
            .await
        {
            Ok(ladder) => ladder,
            Err(error) => {
                let message = format!("preload LADDER ERR ep={}: {error:#}", key.video_id);
                eprintln!("redfruit: {message}");
                self.record_event(message).await;
                return Err(error);
            }
        };
        self.download_prepared(key, ladder, &cancel).await
    }

    /// Probe, download and finalize one episode whose rendition ladder is
    /// already resolved — the shared tail of the single-episode and the batch
    /// preload paths, so both land in the same on-disk cache.
    async fn download_prepared(
        &self,
        key: StreamCacheKey,
        ladder: redfruit_engine::playback::StreamLadder,
        cancel: &AtomicBool,
    ) -> anyhow::Result<()> {
        let profile = DeviceCodecProfile {
            supports_hevc: key.supports_hevc,
            max_height: key.max_height,
        };
        let selected = select_rendition(&ladder.renditions, &profile, key.max_quality)
            .with_context(|| format!("no playable rendition for {}", key.video_id))?;
        let (prepared, total, initial_bytes, primary_url, backup_url) =
            self.probe_source(selected).await.inspect_err(|error| {
                eprintln!("redfruit: preload probe err ep={}: {error:#}", key.video_id);
            })?;
        self.record_event(format!(
            "preload probe ok ep={} total={}",
            key.video_id, total
        ))
        .await;
        let quality = marked_label(selected, &profile, key.max_quality);
        let meta = CachedVideoMeta {
            video_id: key.video_id.clone(),
            total,
            quality: quality.clone(),
        };

        // A full disk or an unusable cache dir falls back to the plain
        // header-only prewarm instead of failing playback.
        let (mut writer, backing) = match self.video_cache().begin_write(&key.disk_key()).await {
            Ok(pair) => pair,
            Err(error) => {
                eprintln!("redfruit: video cache unavailable ({error}); header-only prewarm");
                self.record_event(format!(
                    "preload WRITE OPEN ERR ep={}: {error}; header-only prewarm",
                    key.video_id
                ))
                .await;
                self.park_header_only_prewarm(
                    key.clone(),
                    StreamState::with_client(
                        prepared,
                        selected.key(),
                        primary_url.clone(),
                        backup_url.clone(),
                        total,
                        self.stream_client.clone(),
                    ),
                    quality,
                )
                .await;
                return Ok(());
            }
        };

        // Seed the part file with the bytes the probe already fetched: the
        // clear header first, then the decrypted sample bytes after it.
        let header_len = prepared.header.len() as u64;
        let initial_len = (initial_bytes.len() as u64).min(total) as usize;
        // Seed writes are up to 512 KiB `write(2)` calls and can stall a worker
        // on slow eMMC, so both go through the blocking pool like the chunk
        // loop below. The writer moves in and back out each time.
        let seed = prepared.header.clone();
        let move_result = tokio::task::spawn_blocking(move || {
            let result = writer.write_chunk(&seed);
            (writer, result)
        })
        .await;
        match move_result {
            Ok((returned, Ok(()))) => writer = returned,
            Ok((_, Err(error))) => {
                return Err(anyhow::anyhow!("video cache write failed: {error}"));
            }
            Err(join_error) => {
                return Err(anyhow::anyhow!(
                    "video cache write task failed: {join_error}"
                ));
            }
        }
        if initial_len as u64 > header_len {
            let tail = &initial_bytes[header_len as usize..initial_len];
            let clear = decrypt(tail, header_len as i64, selected.key().as_ref(), &prepared)
                .map_err(engine_error_to_anyhow)?;
            let move_result = tokio::task::spawn_blocking(move || {
                let result = writer.write_chunk(&clear);
                (writer, result)
            })
            .await;
            match move_result {
                Ok((returned, Ok(()))) => writer = returned,
                Ok((_, Err(error))) => {
                    return Err(anyhow::anyhow!("video cache write failed: {error}"));
                }
                Err(join_error) => {
                    return Err(anyhow::anyhow!(
                        "video cache write task failed: {join_error}"
                    ));
                }
            }
        }
        if writer.written() >= total {
            // The probe already fetched the whole file: finalize now.
            let _ = writer.finish(&meta).await;
            self.record_event(format!(
                "preload FINISHED (probe) ep={} total={}",
                key.video_id, total
            ))
            .await;
            return Ok(());
        }

        let state = StreamState::with_disk_backing(
            prepared,
            selected.key(),
            primary_url,
            backup_url,
            total,
            self.stream_client.clone(),
            backing,
        );
        {
            let mut prewarmed = self.prewarmed.lock().await;
            if let Some(pos) = prewarmed
                .iter()
                .position(|(entry_key, _)| entry_key == &key)
            {
                prewarmed.remove(pos);
            }
            prewarmed.push_back((
                key.clone(),
                PrewarmedStream {
                    state: state.clone(),
                    quality,
                },
            ));
            while prewarmed.len() > PREWARM_LIMIT {
                prewarmed.pop_front();
            }
        }
        self.record_event(format!(
            "preload parked ep={} total={} ready={}",
            key.video_id,
            total,
            writer.written()
        ))
        .await;

        // Sequential 512 KiB chunk loop, one at a time, straight to disk.
        // The per-episode cap keeps an unusually long video from owning the
        // whole cache; aborting unlinks the `.part` file while any promoted
        // `StreamState` keeps reading its open descriptor.
        let target = total.min(MAX_CACHED_VIDEO_BYTES);
        while writer.written() < target {
            if cancel.load(Ordering::Acquire) {
                writer.abort().await;
                return Ok(());
            }
            let offset = writer.written();
            let take = ((target - offset) as usize).min(RANGE_CHUNK);
            let chunk = match state.fetch_and_decrypt_chunk(offset, take).await {
                Ok(chunk) => chunk,
                Err(error) => {
                    eprintln!("redfruit: preload fetch failed at {offset}: {error}");
                    writer.abort().await;
                    return Ok(());
                }
            };
            if cancel.load(Ordering::Acquire) {
                writer.abort().await;
                return Ok(());
            }
            // File I/O never blocks a Tokio worker thread: the writer moves in
            // and back out of the blocking pool.
            let move_result = tokio::task::spawn_blocking(move || {
                let result = writer.write_chunk(&chunk);
                (writer, result)
            })
            .await;
            match move_result {
                Ok((returned, Ok(()))) => writer = returned,
                Ok((writer, Err(error))) => {
                    eprintln!("redfruit: preload write failed: {error}");
                    writer.abort().await;
                    return Ok(());
                }
                Err(join_error) => {
                    eprintln!("redfruit: preload write task failed: {join_error}");
                    return Ok(());
                }
            }
        }
        if writer.written() == total {
            let _ = writer.finish(&meta).await;
            self.record_event(format!(
                "preload FINISHED ep={} total={}",
                key.video_id, total
            ))
            .await;
        } else {
            let written = writer.written();
            writer.abort().await;
            self.record_event(format!(
                "preload CAPPED ep={} written={} total={}",
                key.video_id, written, total
            ))
            .await;
        }
        Ok(())
    }

    /// Resolve a video id to its rendition ladder with the real V5 resolver.
    async fn ladder(
        &self,
        video_id: &str,
        profile: DeviceCodecProfile,
        max_quality: i32,
        speculative: bool,
    ) -> anyhow::Result<redfruit_engine::playback::StreamLadder> {
        if let Some(cached) = self.cached_ladder(video_id).await {
            return Ok(cached);
        }
        // Session and resolver construction touch no vendor state, so they
        // stay outside the gate. The scope is minted INSIDE the gate below:
        // its 8 s / 2 s budget must not be spent queued behind another
        // caller's resolve.
        let session = self.playback_session().await;
        let endpoints = Endpoints::from_base(&self.model_base());
        let resolver = PlaybackResolver::with_endpoints(&session, &self.client, endpoints);
        let ladder = {
            // One model request at a time, globally: this guards the vendor's
            // per-client rate window, not per-episode data. Do not narrow it
            // to a per-`video_id` lock.
            let _gate = self.resolve_gate.lock().await;
            let scope = if speculative {
                RequestScope::speculative()
            } else {
                RequestScope::foreground()
            };
            // Must stay inside the gate: a concurrent caller for the same
            // episode waits here, then finds the ladder instead of asking again.
            if let Some(cached) = self.cached_ladder(video_id).await {
                return Ok(cached);
            }
            resolver
                .resolve(&scope, video_id, profile, max_quality, speculative)
                .await
                .map_err(engine_error_to_anyhow)?
        };
        // Both writes are episode-keyed and idempotent, so they run after the
        // gate releases rather than holding up another episode's resolve.
        self.adopt_identity(&session);
        self.store_ladder(video_id, &ladder).await;
        Ok(ladder)
    }

    /// A still-fresh ladder for `video_id`, if one was resolved recently.
    async fn cached_ladder(
        &self,
        video_id: &str,
    ) -> Option<redfruit_engine::playback::StreamLadder> {
        let cache = self.stream_models.lock().await;
        cache
            .get(video_id)
            .filter(|entry| entry.at.elapsed() < LADDER_TTL)
            .map(|entry| entry.ladder.clone())
    }

    async fn store_ladder(&self, video_id: &str, ladder: &redfruit_engine::playback::StreamLadder) {
        let mut cache = self.stream_models.lock().await;
        cache.insert(
            video_id.to_string(),
            CachedLadder {
                ladder: ladder.clone(),
                at: std::time::Instant::now(),
            },
        );
        evict_oldest_if_over(&mut cache, LADDER_CACHE_LIMIT, |entry| entry.at);
    }

    async fn cached_detail(&self, series_id: &str) -> Option<SeriesDetailDto> {
        let cache = self.detail_cache.lock().await;
        cache
            .get(series_id)
            .filter(|entry| entry.at.elapsed() < DETAIL_TTL)
            .map(|entry| entry.detail.clone())
    }

    async fn store_detail(&self, series_id: &str, detail: &SeriesDetailDto) {
        let mut cache = self.detail_cache.lock().await;
        cache.insert(
            series_id.to_string(),
            CachedDetail {
                detail: detail.clone(),
                at: std::time::Instant::now(),
            },
        );
        evict_oldest_if_over(&mut cache, DETAIL_CACHE_LIMIT, |entry| entry.at);
    }

    async fn cached_ranking_boards(&self, outer: &str) -> Option<RankSelectorDto> {
        let cache = self.ranking_boards_cache.lock().await;
        cache
            .get(outer)
            .filter(|entry| entry.at.elapsed() < RANKING_BOARDS_TTL)
            .map(|entry| entry.selector.clone())
    }

    async fn store_ranking_boards(&self, outer: &str, selector: &RankSelectorDto) {
        let mut cache = self.ranking_boards_cache.lock().await;
        cache.insert(
            outer.to_string(),
            CachedRankingBoards {
                selector: selector.clone(),
                at: std::time::Instant::now(),
            },
        );
        evict_oldest_if_over(&mut cache, RANKING_BOARDS_CACHE_LIMIT, |entry| entry.at);
    }

    /// Probe the header region of a rendition and prepare it for streaming.
    ///
    /// Only the bytes [`prepare`] needs are buffered (`ftyp` + `moov`), never the
    /// whole file: the stream proxy pulls the rest in ranges and keeps a bounded
    /// 3 MiB sliding cache. Returns the fetched probe bytes as well so a
    /// preload can seed the disk cache without a duplicate range request.
    ///
    /// The primary URL is probed first; any failure there (a dead 5xx source,
    /// a 302 loop, a malformed index) fails over to the rendition's backup URL
    /// when it is a different source. When the backup wins, the returned URLs
    /// are swapped so the stream state fetches from the working source first
    /// and keeps the original as its own backup.
    async fn probe_source(
        &self,
        rendition: &Rendition,
    ) -> anyhow::Result<(Prepared, u64, Vec<u8>, String, Option<String>)> {
        let key = rendition.key();
        match self.probe_url(&rendition.url, key.as_ref()).await {
            Ok((prepared, total, bytes)) => Ok((
                prepared,
                total,
                bytes,
                rendition.url.clone(),
                rendition.backup_url.clone(),
            )),
            Err(primary_error) => {
                match rendition.backup_url.as_deref() {
                    Some(backup) if backup != rendition.url.as_str() => {
                        match self.probe_url(backup, key.as_ref()).await {
                            Ok((prepared, total, bytes)) => Ok((
                                prepared,
                                total,
                                bytes,
                                backup.to_string(),
                                Some(rendition.url.clone()),
                            )),
                            // Both sources are unusable: the primary error is
                            // the more informative one to surface.
                            Err(_) => Err(primary_error),
                        }
                    }
                    _ => Err(primary_error),
                }
            }
        }
    }

    /// Probe `url` with a doubling range window (starting at
    /// [`HEADER_PROBE_START`]) until [`prepare`] has a complete index or the
    /// [`HEADER_PROBE_LIMIT`] ceiling is reached.
    async fn probe_url(
        &self,
        url: &str,
        key: Option<&[u8; 16]>,
    ) -> anyhow::Result<(Prepared, u64, Vec<u8>)> {
        let mut probe = HEADER_PROBE_START;
        loop {
            let (bytes, total) = self.probe_range(url, probe).await?;
            match prepare(&bytes, key) {
                Ok(prepared) => return Ok((prepared, total, bytes)),
                Err(error) => {
                    let fetched = bytes.len() as u64;
                    // The index is complete (or as complete as we will buffer):
                    // an unplayable header is a real failure, not a short read.
                    if fetched >= total || fetched >= HEADER_PROBE_LIMIT {
                        return Err(engine_error_to_anyhow(error));
                    }
                    probe = (probe * 2).min(HEADER_PROBE_LIMIT);
                }
            }
        }
    }

    /// Read the first `len` bytes of `url`, returning them with the total length.
    ///
    /// Uses the CDN `media_client`, which follows edge redirects (a `302 Found`
    /// hop is normal on the video CDN) and carries the same headers the stream
    /// proxy sends when it pulls ranges.
    async fn probe_range(&self, url: &str, len: u64) -> anyhow::Result<(Vec<u8>, u64)> {
        let response = self
            .media_client
            .get(url)
            .header(
                reqwest::header::RANGE,
                format!("bytes=0-{}", len.saturating_sub(1)),
            )
            .header(reqwest::header::REFERER, STREAM_REFERER)
            .header(reqwest::header::USER_AGENT, VIDEO_UA)
            .header(reqwest::header::ACCEPT_ENCODING, "identity")
            .send()
            .await
            .map_err(|error| probe_failure(format!("cannot reach the playback source: {error}")))?;
        if !response.status().is_success() {
            let status = response.status();
            return Err(probe_failure(format!(
                "playback source answered HTTP {status}"
            )));
        }
        let content_range = response
            .headers()
            .get(reqwest::header::CONTENT_RANGE)
            .and_then(|value| value.to_str().ok())
            .and_then(parse_content_range);
        let honoured_range = content_range.is_some();
        let total = match content_range {
            Some((start, end, total)) => {
                if start != 0 {
                    bail!("playback source answered a range that does not start at 0");
                }
                total.or_else(|| end.map(|end| end + 1))
            }
            None => response.content_length(),
        }
        .unwrap_or(0);
        // A server that ignores `Range` would hand us the whole file; refuse it
        // before it is buffered.
        if !honoured_range && total > HEADER_PROBE_LIMIT {
            bail!("playback source ignores range requests ({total} bytes)");
        }
        let bytes = response
            .bytes()
            .await
            .context("truncated playback source")?;
        if bytes.len() as u64 > HEADER_PROBE_LIMIT {
            bail!(
                "playback source sent {} bytes for a header probe",
                bytes.len()
            );
        }
        if total == 0 {
            bail!("playback source reported no length");
        }
        Ok((bytes.to_vec(), total))
    }

    /// The loopback listener every stream token is served from.
    async fn stream_listener(&self) -> anyhow::Result<Arc<Server>> {
        let mut slot = self.stream_listener.lock().await;
        if let Some(server) = slot.as_ref() {
            // The axum task lives on whichever runtime spawned it (per-test
            // runtimes in the offline tests), so a stored handle can be dead:
            // verify the port still accepts before handing it out again.
            if listener_alive(&server.url("/")).await {
                return Ok(server.clone());
            }
            slot.take();
        }
        let server =
            Arc::new(Server::start(stream_server(self.slots.clone()), "127.0.0.1:0").await?);
        *slot = Some(server.clone());
        Ok(server)
    }

    /// Close the loopback stream listener. Every token it served is dead once a
    /// new identity replaces the one the renditions were signed for.
    async fn close_stream_listener(&self) {
        let previous = self.stream_listener.lock().await.take();
        if let Some(previous) = previous {
            // Someone still holding a handle just aborts the task on drop.
            if let Ok(server) = Arc::try_unwrap(previous) {
                server.stop().await;
            }
        }
    }

    async fn prepare_stream_state(
        &self,
        video_id: &str,
        profile: DeviceCodecProfile,
        max_quality: i32,
        speculative: bool,
    ) -> anyhow::Result<PrewarmedStream> {
        let ladder = self
            .ladder(video_id, profile, max_quality, speculative)
            .await?;
        let selected = select_rendition(&ladder.renditions, &profile, max_quality)
            .with_context(|| format!("no playable rendition for {video_id}"))?;
        let (prepared, total, _, primary_url, backup_url) = self.probe_source(selected).await?;
        Ok(PrewarmedStream {
            state: StreamState::with_client(
                prepared,
                selected.key(),
                primary_url,
                backup_url,
                total,
                self.stream_client.clone(),
            ),
            quality: marked_label(selected, &profile, max_quality),
        })
    }

    async fn promote_stream(&self, prewarmed: PrewarmedStream) -> anyhow::Result<ActiveStream> {
        let token = self.slots.insert(prewarmed.state);
        let server = self.stream_listener().await?;
        Ok(ActiveStream {
            url: server.url(&format!("/stream/{token}")),
            quality: prewarmed.quality,
            token,
        })
    }

    async fn build_stream(
        &self,
        video_id: &str,
        profile: DeviceCodecProfile,
        max_quality: i32,
    ) -> anyhow::Result<ActiveStream> {
        let prepared = self
            .prepare_stream_state(video_id, profile, max_quality, false)
            .await?;
        self.promote_stream(prepared).await
    }

    /// Fetch the SSR player page and parse its comment blocks.
    /// Anonymous commentapi POST (live-verified contract, see
    /// `docs/plan/08-LIVE-FIXES-LOG.md` Stage 19): the episode id rides in the
    /// path, the query is the fixed device set, and the headers carry the
    /// `CommentSignature` set. A registered guest identity is used when one is
    /// already cached; otherwise the verified placeholder ids answer on their
    /// own (never registering here keeps the mock-upstream tests offline).
    async fn commentapi_post(
        &self,
        episode_id: &str,
        source: &str,
        channel: &str,
        body: &str,
    ) -> anyhow::Result<String> {
        let now = now_ms();
        let (device_id, iid) = {
            let slot = self.guest.lock().await;
            match slot.as_ref() {
                Some(map) => (
                    map.get("device_id")
                        .cloned()
                        .unwrap_or_else(|| COMMENTAPI_DEVICE_ID.to_string()),
                    map.get("iid")
                        .cloned()
                        .unwrap_or_else(|| COMMENTAPI_IID.to_string()),
                ),
                None => (COMMENTAPI_DEVICE_ID.to_string(), COMMENTAPI_IID.to_string()),
            }
        };
        let pairs = redfruit_engine::social::comments::commentapi_query(&device_id, &iid, now);
        let query = vendor::encode_query(&pairs);
        let headers = redfruit_engine::social::comments::comment_signature_headers(
            &query, now, source, channel,
        );
        // Live traffic goes to the commentapi host the catalog base doesn't
        // serve; tests point `REDFRUIT_API_BASE` at a local mock instead.
        let base = match std::env::var("REDFRUIT_API_BASE") {
            Ok(base) if !base.is_empty() => base.trim_end_matches('/').to_string(),
            _ => COMMENTAPI_HOST.to_string(),
        };
        let url = format!(
            "{}{}?{}",
            base,
            redfruit_engine::social::comments::commentapi_path(episode_id),
            query
        );
        let fetch = RequestScope::foreground()
            .sign_and_fetch_with(&self.client, &url, Some(body), &headers)
            .await
            .map_err(engine_error_to_anyhow)?;
        if fetch.text.trim().is_empty() {
            return Err(engine_error_to_anyhow(EngineError::EmptyResponse));
        }
        Ok(fetch.text)
    }

    async fn ssr_comments(
        &self,
        series_id: &str,
        episode_id: &str,
    ) -> anyhow::Result<redfruit_engine::social::comments::CommentPage> {
        let base = std::env::var("REDFRUIT_WEB_BASE")
            .unwrap_or_else(|_| "https://hongguoduanju.com".to_string());
        let url = format!(
            "{}/player/{}/{}",
            base.trim_end_matches('/'),
            urlencode(series_id),
            urlencode(episode_id)
        );
        let response = self.client.get(&url).send().await?;
        if !response.status().is_success() {
            bail!("ssr comment page answered {}", response.status());
        }
        let html = response.text().await?;
        redfruit_engine::social::comments::public_comments_fallback(series_id, episode_id, &html)
            .map_err(engine_error_to_anyhow)
    }

    /// Persist the signing identity alongside a newly authorized account cookie.
    fn credentials_with_device(&self, credentials_json: &str) -> anyhow::Result<String> {
        let credentials = CloudCredentials::parse(credentials_json)?;
        let device = credentials.overlay(self.device_snapshot());
        let device_id = device.get("device_id").cloned().unwrap_or_default();
        let install_id = device
            .get("install_id")
            .or_else(|| device.get("iid"))
            .cloned()
            .unwrap_or_default();
        Ok(CloudCredentials {
            cookie: credentials.cookie,
            device_id,
            install_id,
            device,
        }
        .to_json())
    }

    /// Signed catalog GET carrying the account cookie (`CloudAccount` reads).
    ///
    /// The account endpoints validate the same signed device fingerprint the
    /// content endpoints do, so an unsigned request answers a blank `200`. The
    /// cookie rides on top of the signer headers. Offline tests point
    /// `REDFRUIT_API_BASE` at a mock and reuse the device snapshot; a live run
    /// registers the guest identity once.
    async fn signed_cloud_get(
        &self,
        path: &str,
        extra: &[(&str, String)],
        credentials: &CloudCredentials,
    ) -> anyhow::Result<String> {
        let device = self.cloud_device(credentials).await;
        let mut pairs =
            vendor::catalog_params_with_version(&device, now_ms(), vendor::CLOUD_GET_VERSION);
        for (key, value) in extra {
            pairs.push(((*key).to_string(), value.clone()));
        }
        let device: Vec<(String, String)> =
            device.iter().map(|(k, v)| (k.clone(), v.clone())).collect();
        let base = format!("{}{}", self.api_base().trim_end_matches('/'), path);
        let (url, mut headers) = {
            let signer = vendor::signer(&device);
            vendor::signed_get_pairs(&signer, &base, &pairs, &device)
        };
        headers.push(("Cookie".to_string(), credentials.cookie.clone()));
        let fetch = RequestScope::foreground()
            .sign_and_fetch_with(&self.client, &url, None, &headers)
            .await
            .map_err(engine_error_to_anyhow)?;
        if fetch.text.trim().is_empty() {
            bail!("upstream returned an empty body for {url}");
        }
        Ok(fetch.text)
    }

    /// [`signed_cloud_get`] for the progress/subscribe POSTs.
    async fn signed_cloud_post(
        &self,
        path: &str,
        extra: &[(&str, String)],
        credentials: &CloudCredentials,
        payload: &str,
    ) -> anyhow::Result<String> {
        self.signed_cloud_post_bytes(path, extra, credentials, payload.as_bytes(), false)
            .await
    }

    /// POST the exact bytes that were signed. Gzip responses are not required,
    /// but the request signature covers the compressed representation.
    async fn signed_cloud_post_bytes(
        &self,
        path: &str,
        extra: &[(&str, String)],
        credentials: &CloudCredentials,
        payload: &[u8],
        gzip: bool,
    ) -> anyhow::Result<String> {
        let device = self.cloud_device(credentials).await;
        let mut pairs =
            vendor::catalog_params_with_version(&device, now_ms(), vendor::CLOUD_POST_VERSION);
        for (key, value) in extra {
            pairs.push(((*key).to_string(), value.clone()));
        }
        let device: Vec<(String, String)> =
            device.iter().map(|(k, v)| (k.clone(), v.clone())).collect();
        let base = format!("{}{}", self.api_base().trim_end_matches('/'), path);
        let (url, mut headers) = {
            let signer = vendor::signer(&device);
            vendor::signed_post_bytes(&signer, &base, &pairs, payload, &device)
        };
        headers.push(("Cookie".to_string(), credentials.cookie.clone()));

        let mut request = self
            .client
            .post(&url)
            .header(reqwest::header::CONTENT_TYPE, "application/json")
            .header(reqwest::header::ACCEPT, "application/json")
            .body(payload.to_vec());
        if gzip {
            request = request.header(reqwest::header::CONTENT_ENCODING, "gzip");
        }
        for (name, value) in &headers {
            request = request.header(name.as_str(), value.as_str());
        }
        let response = request.send().await?;
        let status = response.status();
        if status == reqwest::StatusCode::TOO_MANY_REQUESTS {
            return Err(engine_error_to_anyhow(EngineError::RateLimited {
                retry_after_secs: None,
            }));
        }
        if !status.is_success() && !status.is_redirection() {
            return Err(engine_error_to_anyhow(EngineError::UpstreamRejected {
                code: i32::from(status.as_u16()),
            }));
        }
        Ok(response.text().await?)
    }

    /// The identity account calls sign with: the persisted registration on a
    /// live run, the raw device snapshot in offline tests (which point
    /// `REDFRUIT_API_BASE` at a mock and must not hit the registration server).
    async fn cloud_device(&self, credentials: &CloudCredentials) -> BTreeMap<String, String> {
        let device = if std::env::var("REDFRUIT_API_BASE")
            .map(|base| !base.trim().is_empty())
            .unwrap_or(false)
        {
            self.device_snapshot()
        } else {
            self.ensure_guest()
                .await
                .unwrap_or_else(|_| self.device_snapshot())
        };
        credentials.overlay(device)
    }

    /// One batched `multi-detail` read for cloud history/reservation metadata.
    async fn cloud_metadata(
        &self,
        credentials: &CloudCredentials,
        ids: Vec<String>,
    ) -> BTreeMap<String, CloudMetadata> {
        if ids.is_empty() {
            return BTreeMap::new();
        }
        let body = match self
            .signed_cloud_get(
                "/reading/bookapi/multi-detail/v1/",
                &[("book_id", ids.join(",")), ("book_type", "2".to_string())],
                credentials,
            )
            .await
        {
            Ok(body) => body,
            Err(_) => return BTreeMap::new(),
        };
        cloud_metadata_from(&body)
    }
}

impl EngineApi for RealEngine {
    fn init(
        &self,
        cache_dir: String,
        stored_device_json: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<EngineInitDto>> {
        Box::pin(async move {
            *self.cache_dir.write().expect("cache dir lock") = cache_dir.clone();
            // A proxy started before `init()` may still hold the old (temp-dir)
            // cache; drop it so the next image request rebinds to the new dir.
            self.image.lock().await.take();
            // A previous launch may have crashed mid-download: sweep the stale
            // `.part`/`.tmp` artifacts before anything reads the cache.
            self.video_cache().cleanup_orphaned_parts().await;
            // A stored device blob is re-parsed through the engine so the id
            // validation rules stay in one place.
            if let Some(json) = stored_device_json.as_deref() {
                let registered: Option<Registered> = parse_registered(json, &[]);
                if let Some(registered) = registered {
                    let mut device = self.device.write().expect("device lock");
                    device.insert("device_id".into(), registered.device_id);
                    device.insert("install_id".into(), registered.install_id);
                }
                // A stored blob replaces whatever identity a session cached.
                self.forget_playback_session().await;
                self.stream_models.lock().await.clear();
                self.detail_cache.lock().await.clear();
                self.ranking_boards_cache.lock().await.clear();
            }
            Ok(EngineInitDto {
                device_id: self.device_id(),
                install_id: self.install_id(),
                cache_dir,
            })
        })
    }

    fn home_feed(
        &self,
        page: i32,
        cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move {
            // The vendor rejects a bare path with `100103 PARAM_INVALID`; the
            // parameter set, paging pair and hosts all come from `catalog::vendor`.
            let page = page.max(1);
            // The recommendation feed must stay anonymous when no registered
            // identity exists: sending the vendor's static `device_id`/`iid`
            // makes it answer `110 ILLEGAL_ACCESS` (`RecommendationFeed.kt:213`).
            let identity = self.registered_catalog_identity().await;
            let headers = vendor::catalog_headers(&self.catalog_extra_headers());
            if page == 1 {
                // Bug 1: a fresh first screen restarts the continuation context,
                // but the recent-ids ring survives so the chained
                // `cell/change/v1` can filter the cards just delivered.
                *self.feed_flow.lock().await = None;
                {
                    let mut slot = self.feed_cursor.lock().await;
                    slot.offset = 0;
                    slot.seen = slot.recent_seen.iter().cloned().collect();
                }

                // 1. The `tab/v1` bootstrap screen.
                let tab_params = vendor::tab_params(&identity, now_ms(), 0, "");
                let tab_path = format!("{TAB_PATH}?{}", vendor::encode_query(&tab_params));
                let tab_body = self
                    .catalog_hosts()
                    .fetch_text_with(&self.client, &tab_path, &headers)
                    .await
                    .map_err(engine_error_to_anyhow)?;
                let bootstrap = home_feed(&tab_body).map_err(engine_error_to_anyhow)?;

                // 2. The continuation flow the tab advertises decides whether
                // one `cell/change/v1` read can lead the screen with dynamic
                // recommendations instead of the same two pinned cards.
                let flow = cell_flow_from(&tab_body);
                *self.feed_flow.lock().await = flow.clone();
                let mut items = bootstrap.items;
                if let Some(flow) = flow.as_ref() {
                    let (offset, filter_ids) = {
                        let slot = self.feed_cursor.lock().await;
                        let mut ids: Vec<String> = slot.recent_seen.iter().cloned().collect();
                        for card in &items {
                            if !card.id.is_empty() && !ids.contains(&card.id) {
                                ids.push(card.id.clone());
                            }
                        }
                        (items.len() as i64, ids)
                    };
                    let cell_params =
                        vendor::cell_change_params(&identity, now_ms(), offset, flow, &filter_ids);
                    let cell_path =
                        format!("{CELL_CHANGE_PATH}?{}", vendor::encode_query(&cell_params));
                    // A transient `cell/change/v1` failure degrades to the
                    // bootstrap screen; Home must never error on it.
                    if let Ok(cell_body) = self
                        .catalog_hosts()
                        .fetch_text_with(&self.client, &cell_path, &headers)
                        .await
                    {
                        if let Ok(dynamic) = home_cell_feed(&cell_body, 1) {
                            if !dynamic.items.is_empty() {
                                items = merge_leading(dynamic.items, items);
                            }
                        }
                    }
                }

                // 3. Record the continuation state: the offset advances by the
                // cards actually delivered and every delivered id joins `seen`
                // and the refresh ring.
                let delivered = items.len();
                {
                    let mut slot = self.feed_cursor.lock().await;
                    remember_delivered(&mut slot, &items);
                    slot.offset = slot.offset.saturating_add(delivered as i64);
                }
                return Ok(to_page(redfruit_engine::catalog::CatalogPage {
                    items,
                    page,
                    next_cursor: bootstrap.next_cursor,
                    has_more: bootstrap.has_more,
                }));
            }

            let flow = self.feed_flow.lock().await.clone();
            let (offset, seen) = {
                let slot = self.feed_cursor.lock().await;
                (slot.offset, slot.seen.clone())
            };
            let session = cursor.unwrap_or_default();
            let params = match flow.as_ref() {
                Some(flow) => vendor::cell_change_params(&identity, now_ms(), offset, flow, &seen),
                None => vendor::tab_params(&identity, now_ms(), offset, &session),
            };
            let base = match flow {
                Some(_) => CELL_CHANGE_PATH,
                None => TAB_PATH,
            };
            let path = format!("{base}?{}", vendor::encode_query(&params));
            let body = self
                .catalog_hosts()
                .fetch_text_with(&self.client, &path, &headers)
                .await
                .map_err(engine_error_to_anyhow)?;

            let parsed = if flow.is_some() {
                home_cell_feed(&body, page)
            } else {
                home_feed(&body)
            }
            .map_err(engine_error_to_anyhow)?;

            // Remember the continuation context (`RecommendationFeed.cellFlow`) and
            // advance the vendor offset by the cards actually delivered.
            *self.feed_flow.lock().await = cell_flow_from(&body);
            {
                let mut slot = self.feed_cursor.lock().await;
                remember_delivered(&mut slot, &parsed.items);
                slot.offset = slot.offset.saturating_add(parsed.items.len() as i64);
            }
            Ok(to_page(parsed))
        })
    }

    fn search(&self, query: String, page: i32) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move {
            // `/search/tab/v` validates the guest identity and the full device
            // fingerprint; without them it answers `100103 PARAM_INVALID`.
            let page = page.max(1);
            // Bug 6: page 2+ must resume the vendor's search session — the
            // `next_offset` the previous page echoed plus its `search_id` /
            // `passback` tokens — instead of re-running the query from scratch.
            let (offset, search_id, passback) = {
                let mut slot = self.search_cursor.lock().await;
                if page <= 1 || slot.query != query {
                    *slot = SearchCursor {
                        query: query.clone(),
                        ..SearchCursor::default()
                    };
                }
                (
                    slot.next_offset,
                    slot.search_id.clone(),
                    slot.passback.clone(),
                )
            };
            let guest = self.ensure_guest().await?;
            let pairs = vendor::search_params_with_cursor(
                &guest,
                now_ms(),
                &query,
                20,
                offset,
                "11",
                &search_id,
                &passback,
            );
            let body = self
                .signed_get_pairs("/reading/bookapi/search/tab/v", &pairs, &guest)
                .await?;
            let mut found =
                search_page(&body, SearchKind::Short).map_err(engine_error_to_anyhow)?;
            {
                let mut slot = self.search_cursor.lock().await;
                if slot.query == query {
                    slot.next_offset = found
                        .next_offset
                        .unwrap_or(offset + found.items.len() as i64)
                        .max(offset + found.items.len() as i64);
                    slot.search_id = std::mem::take(&mut found.search_id);
                    slot.passback = std::mem::take(&mut found.passback);
                }
            }
            let mut catalog = found.into_catalog_page(page);
            catalog.items = prioritize(catalog.items, &query);
            Ok(to_page(catalog))
        })
    }

    fn series_detail(&self, series_id: String) -> BoxFuture<'_, anyhow::Result<SeriesDetailDto>> {
        Box::pin(async move {
            if let Some(cached) = self.cached_detail(&series_id).await {
                return Ok(cached);
            }
            let body = self
                .signed_get_text(
                    "/reading/bookapi/multi-detail/v1/",
                    &[
                        ("book_id", series_id.clone()),
                        ("book_type", "2".to_string()),
                    ],
                )
                .await?;
            let mut detail = detail_merge(&body).map_err(engine_error_to_anyhow)?;
            // `multi-detail` echoes a `series_id` that is not a valid `book_id`
            // (book 7711774188112972825 → series_id 7712095600141862927 → empty
            // detail). Every other surface keys on the book id, so the requested
            // id wins.
            detail.id = series_id.clone();
            // `multi-detail` carries the metadata but not the episode directory.
            // The player's own read does, so fetch it when the list is empty.
            if detail.episodes.is_empty() {
                if let Ok(guest) = self.ensure_guest().await {
                    let pairs = vendor::catalog_params(&guest, now_ms());
                    let payload = vendor::series_body(&series_id);
                    if let Ok(raw) = self
                        .signed_post_text(
                            "/novel/player/video_detail/v1/",
                            &pairs,
                            &payload,
                            &guest,
                        )
                        .await
                    {
                        if let Ok(episodes) =
                            redfruit_engine::catalog::detail::episodes_from_series(&raw)
                        {
                            if !episodes.is_empty() {
                                detail.total_episodes =
                                    detail.total_episodes.max(episodes.len() as u32);
                                detail.episodes = episodes;
                            }
                        }
                    }
                }
            }
            let dto = to_detail(detail);
            self.store_detail(&series_id, &dto).await;
            Ok(dto)
        })
    }

    fn related_works(
        &self,
        series_id: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<RelatedWorkDto>>> {
        Box::pin(async move {
            // The related-video rail is a signed plan feed; the unsigned
            // `/related/v1/` path answers a blank 200. Use the guest identity
            // and a fresh `session_uuid` exactly like the shipped client.
            let guest = self.ensure_guest().await?;
            let session_uuid = vendor::random_session_uuid();
            let pairs = vendor::plan_params(
                &guest,
                now_ms(),
                "select_panel_recommend",
                &series_id,
                &session_uuid,
            );
            let body = self
                .signed_get_pairs("/reading/bookapi/plan/v1/", &pairs, &guest)
                .await?;
            let works = redfruit_engine::catalog::parse_related(&body, &series_id)
                .map_err(engine_error_to_anyhow)?;
            let ordered = redfruit_engine::catalog::order_by_season(works);
            Ok(ordered
                .into_iter()
                .map(|work| RelatedWorkDto {
                    series: to_card(work.series),
                    season_number: work.season_number,
                    upcoming: work.upcoming,
                })
                .collect())
        })
    }

    fn producer_works(
        &self,
        producer_id: String,
        producer_name: String,
        page: i32,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move {
            let device = self.ensure_guest().await?;
            let now = now_ms();

            // The detail screen's producer `media_id` is *not* a profile user
            // id — its profile resolves to a placeholder `用户…` account with
            // no 剧作 tab. Resolve the real account from a name search's
            // celebrity cell; fall back to the supplied id when the name is
            // missing or yields no celebrity match.
            let mut user_id = producer_id.clone();
            let mut cached_search: Option<String> = None;
            if !producer_name.trim().is_empty() {
                let pairs = vendor::search_params(&device, now, &producer_name, 20, 0, "11");
                let search = self
                    .signed_get_pairs("/reading/bookapi/search/tab/v1/", &pairs, &device)
                    .await?;
                if let Some(resolved) =
                    redfruit_engine::catalog::parse_celebrity_user_id(&search, &producer_name)
                {
                    user_id = resolved;
                }
                if page <= 1 {
                    cached_search = Some(search);
                }
            }

            // Find the 剧作 tab (defaults to 11 / 0 when the tabs call fails or
            // the studio has no sub-tabs), then read one page of its works.
            let works_path = vendor::user_works_path(&user_id);
            let pairs = vendor::catalog_params(&device, now);
            let (tab_type, sub_tab_type) = {
                let tabs_body = vendor::user_works_tabs_body(&user_id);
                match self
                    .signed_post_text(&works_path, &pairs, &tabs_body, &device)
                    .await
                {
                    Ok(raw) => redfruit_engine::catalog::parse_works_tab(&raw).unwrap_or((11, 0)),
                    Err(_) => (11, 0),
                }
            };
            let items_body = vendor::user_works_body(&user_id, "", tab_type, sub_tab_type);
            let raw = self
                .signed_post_text(&works_path, &pairs, &items_body, &device)
                .await;
            match raw.map(|body| redfruit_engine::catalog::parse_user_works(&body)) {
                Ok(Ok((works, has_more))) if !works.is_empty() => {
                    return Ok(CatalogPageDto {
                        items: works.into_iter().map(to_card).collect(),
                        page,
                        next_cursor: None,
                        has_more,
                    });
                }
                Ok(Ok(_)) if !producer_name.trim().is_empty() => {}
                Ok(Err(_)) if !producer_name.trim().is_empty() => {}
                Err(_) if !producer_name.trim().is_empty() => {}
                Ok(Ok((works, has_more))) => {
                    return Ok(CatalogPageDto {
                        items: works.into_iter().map(to_card).collect(),
                        page,
                        next_cursor: None,
                        has_more,
                    });
                }
                Ok(Err(err)) => return Err(engine_error_to_anyhow(err)),
                Err(err) => return Err(err),
            }

            // Best-effort fallback: a studio whose person-page exposes no works
            // (e.g. `data_list` absent or empty) still surfaces its catalogue
            // via a name search verified against studio credits in the search
            // payload.
            let search = match cached_search {
                Some(search) => search,
                None => {
                    let offset = ((page.max(1) - 1) as i64) * 20;
                    let pairs =
                        vendor::search_params(&device, now, &producer_name, 20, offset, "11");
                    self.signed_get_pairs("/reading/bookapi/search/tab/v1/", &pairs, &device)
                        .await?
                }
            };
            let expected = redfruit_engine::catalog::Producer {
                id: producer_id,
                name: producer_name,
            };
            let credits = redfruit_engine::catalog::search_credits_for(&search, &expected);
            let found = redfruit_engine::catalog::producer_works(
                &search,
                &expected,
                &credits,
                redfruit_engine::catalog::SearchKind::Short,
                page,
            )
            .map_err(engine_error_to_anyhow)?;
            Ok(CatalogPageDto {
                items: found.works.into_iter().map(to_card).collect(),
                page: found.page,
                next_cursor: None,
                has_more: found.has_more,
            })
        })
    }

    fn resolve_stream(
        &self,
        video_id: String,
        supports_hevc: bool,
        max_height: u32,
        speculative: bool,
    ) -> BoxFuture<'_, anyhow::Result<StreamLadderDto>> {
        Box::pin(async move {
            let profile = DeviceCodecProfile {
                supports_hevc,
                max_height,
            };
            let ladder = self
                .ladder(&video_id, profile, max_height as i32, speculative)
                .await?;
            let renditions: Vec<StreamRenditionDto> = ladder
                .renditions
                .iter()
                .map(|row| StreamRenditionDto {
                    url: row.url.clone(),
                    quality: row.label.clone(),
                    key: row.key().map(hex::encode).unwrap_or_default(),
                    backup_url: row.backup_url.clone(),
                })
                .collect();
            let selected_index = select_rendition(&ladder.renditions, &profile, max_height as i32)
                .and_then(|selected| renditions.iter().position(|row| row.url == selected.url))
                .unwrap_or(0);
            Ok(StreamLadderDto {
                renditions,
                selected_index,
            })
        })
    }

    fn qr_begin(&self) -> BoxFuture<'_, anyhow::Result<QrSessionDto>> {
        Box::pin(async move {
            let mut slot = self.qr_login.lock().await;
            // Starting over revokes the old cookie jar even if minting the new
            // code fails; a later poll can never resurrect the previous flow.
            slot.take();
            let login = QrLogin::begin(&self.client, &self.passport_base())
                .await
                .map_err(engine_error_to_anyhow)?;
            let session = login.session();
            *slot = Some(login);
            Ok(QrSessionDto {
                session_token: session.session_token,
                qr_url: session.qr_url,
                app_auth_url: session.app_auth_url,
                expires_at_ms: session.expires_at_ms as i64,
            })
        })
    }

    fn qr_poll(&self, session_token: String) -> BoxFuture<'_, anyhow::Result<QrStatusDto>> {
        Box::pin(async move {
            let mut slot = self.qr_login.lock().await;
            let matches = slot
                .as_ref()
                .is_some_and(|login| login.session_token() == session_token);
            if !matches {
                // QrStatusDto cannot carry a replacement QR session, so silently
                // starting one here would strand the UI on the old token. Reject
                // stale/unknown polls; the controller's retry calls qr_begin.
                bail!("QrSessionMismatch: start a new QR login before polling");
            }
            let status = slot
                .as_mut()
                .expect("matching QR session exists")
                .poll(&self.client)
                .await
                .map_err(engine_error_to_anyhow)?;
            let terminal = !matches!(status, QrStatus::Pending | QrStatus::Scanned);
            if terminal {
                slot.take();
            }
            let status = match status {
                QrStatus::Authorized { credentials_json } => QrStatus::Authorized {
                    credentials_json: self.credentials_with_device(&credentials_json)?,
                },
                other => other,
            };
            Ok(qr_state(status))
        })
    }

    fn discover_filtered(
        &self,
        selections: Vec<DiscoverFilterSelectionDto>,
        page: i32,
        cursor: Option<String>,
        force_refresh: bool,
    ) -> BoxFuture<'_, anyhow::Result<DiscoverFilteredPageDto>> {
        Box::pin(async move {
            // Canonical key: selections sorted so two UIs that publish the same
            // chips in a different order share one entry.
            let mut parts: Vec<String> = selections
                .iter()
                .map(|selection| format!("{}={}", selection.group_type, selection.option_id))
                .collect();
            parts.sort();
            let key = format!(
                "{}|p={}|c={}",
                parts.join("&"),
                page,
                cursor.as_deref().unwrap_or("")
            );

            if !force_refresh {
                let cache = self.discover_cache.lock().await;
                if let Some(entry) = cache.get(&key) {
                    if entry.at.elapsed() < DISCOVER_TTL {
                        return Ok(entry.page.clone());
                    }
                }
            }

            let raw_cursor = cursor.as_deref().unwrap_or("");
            let (offset_raw, session_id) = match raw_cursor.split_once(':') {
                Some((offset, session)) => (offset, session),
                None => (raw_cursor, ""),
            };
            let offset = offset_raw.parse::<i64>().unwrap_or(0);
            let pairs_sel: Vec<(String, String)> = selections
                .iter()
                .map(|selection| (selection.group_type.clone(), selection.option_id.clone()))
                .collect();
            let body = vendor::discover_filter_body(&pairs_sel, offset, 24, session_id);
            let device = self.ensure_guest().await?;
            let pairs = vendor::catalog_params(&device, now_ms());
            let raw = self
                .signed_post_text(vendor::DISCOVER_LANDPAGE_PATH, &pairs, &body, &device)
                .await?;
            let parsed = filtered_discover_page(&raw, page.max(1), offset, session_id)
                .map_err(engine_error_to_anyhow)?;
            let dto = DiscoverFilteredPageDto {
                items: parsed.items.into_iter().map(to_card).collect(),
                groups: parsed
                    .groups
                    .into_iter()
                    .map(|group| DiscoverFilterGroupDto {
                        group_type: group.group_type,
                        label: group.label,
                        options: group
                            .options
                            .into_iter()
                            .map(|option| DiscoverFilterOptionDto {
                                id: option.id,
                                label: option.label,
                            })
                            .collect(),
                    })
                    .collect(),
                page: parsed.page,
                next_cursor: parsed.next_cursor,
                has_more: parsed.has_more,
            };
            let mut cache = self.discover_cache.lock().await;
            cache.insert(
                key,
                CachedDiscoverPage {
                    page: dto.clone(),
                    at: std::time::Instant::now(),
                },
            );
            evict_oldest_if_over(&mut cache, DISCOVER_CACHE_LIMIT, |entry| entry.at);
            Ok(dto)
        })
    }

    /// Clear only the dedicated cover-image cache. The general image cache and
    /// downloaded episodes are unaffected; see [`Self::clear_image_cache`].
    fn clear_cover_cache(&self) -> BoxFuture<'_, anyhow::Result<u64>> {
        Box::pin(async move {
            let slot = self.image.lock().await;
            Ok(match slot.as_ref() {
                Some(proxy) => proxy.clear().await,
                None => ImageCache::new(self.cover_cache_dir()).clear().await,
            })
        })
    }

    fn diagnostics_snapshot(&self) -> BoxFuture<'_, anyhow::Result<DiagnosticsDto>> {
        Box::pin(async move {
            // Cover art lives in its own budget and is reported separately so
            // Settings can clear it without dropping downloaded episodes.
            // Before the proxy starts there is no live handle to ask, so this
            // throwaway one cold-scans the directory once (see
            // `ImageCache::total_bytes`); it must not report 0.
            let cover_cache_bytes = {
                let slot = self.image.lock().await;
                match slot.as_ref() {
                    Some(proxy) => proxy.bytes_on_disk().await,
                    None => ImageCache::new(self.cover_cache_dir()).total_bytes().await,
                }
            };
            // The general image cache (from older launches) and the decrypted
            // episode cache share the legacy `cache_bytes` budget.
            let mut cache_bytes = ImageCache::new(self.image_cache_dir()).total_bytes().await;
            cache_bytes += self.video_cache().total_bytes().await;
            Ok(DiagnosticsDto {
                device_id: self.device_id(),
                app_version: env!("CARGO_PKG_VERSION").to_string(),
                cache_bytes,
                cover_cache_bytes,
                active_streams: self.streams.lock().await.len() as u32,
                preload_events: self.preload_events.lock().await.iter().cloned().collect(),
            })
        })
    }

    fn clear_image_cache(&self) -> BoxFuture<'_, anyhow::Result<u64>> {
        Box::pin(async move {
            // A running preload writes into the cache we are about to clear.
            self.cancel_active_preload().await;
            self.prewarmed.lock().await.clear();
            // Cover art is deliberately kept: it is cheap to reuse and is
            // cleared only through `clear_cover_cache`.
            let legacy_image_freed = ImageCache::new(self.image_cache_dir()).clear().await;
            let video_freed = self.video_cache().clear().await;
            self.discover_cache.lock().await.clear();
            self.ranking_pages_cache.lock().await.clear();
            self.ranking_boards_cache.lock().await.clear();
            self.detail_cache.lock().await.clear();
            Ok(legacy_image_freed + video_freed)
        })
    }

    fn discover_categories(&self) -> BoxFuture<'_, anyhow::Result<Vec<CategoryTabDto>>> {
        Box::pin(async move {
            // The category tabs come from the signed category-front endpoint
            // (`data.category_tab_config.tab_list[]`); the unsigned landpage
            // answers with a blank 200.
            let device = self.ensure_guest().await?;
            let pairs = vendor::catalog_params(&device, now_ms());
            let body = self
                .signed_get_pairs(vendor::CATEGORY_FRONT_PATH, &pairs, &device)
                .await?;
            let tabs = categories_from(&body).map_err(engine_error_to_anyhow)?;
            Ok(tabs
                .into_iter()
                .map(|tab| CategoryTabDto {
                    id: tab.id,
                    label: tab.label,
                    topics: tab
                        .topics
                        .into_iter()
                        .map(|topic| TopicChipDto {
                            id: topic.id,
                            label: topic.label,
                        })
                        .collect(),
                })
                .collect())
        })
    }

    fn discover_feed(
        &self,
        category_id: String,
        topic_id: Option<String>,
        page: i32,
        cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move {
            let device = self.ensure_guest().await?;
            // The cursor encodes "offset:session_id" so the next page resumes
            // on the same feed session; a missing cursor starts at offset 0.
            let (offset, session_id) = match cursor.as_deref() {
                Some(raw) => {
                    let mut parts = raw.splitn(2, ':');
                    let offset = parts
                        .next()
                        .and_then(|s| s.parse::<i64>().ok())
                        .unwrap_or(0);
                    let session = parts.next().unwrap_or("").to_string();
                    (offset, session)
                }
                None => (0, String::new()),
            };
            // Bug 3: a 36-card page halves the round trips per scroll; upstream
            // echoes `next_offset = offset + delivered`, so whatever size it
            // actually serves still advances safely through the cursor.
            let body = vendor::short_filter_body(offset, 36, &session_id);
            let pairs = vendor::catalog_params(&device, now_ms());
            let raw = self
                .signed_post_text(vendor::DISCOVER_LANDPAGE_PATH, &pairs, &body, &device)
                .await?;
            let mut catalog_page = discover_page(&raw, page).map_err(engine_error_to_anyhow)?;
            if catalog_page.has_more {
                let next = catalog_page
                    .next_cursor
                    .clone()
                    .unwrap_or_else(|| (offset + catalog_page.items.len() as i64).to_string());
                if let Some(session) = serde_json::from_str::<serde_json::Value>(&raw)
                    .ok()
                    .and_then(|value| {
                        value
                            .get("data")
                            .and_then(|data| data.get("session_id"))
                            .and_then(|s| s.as_str())
                            .filter(|s| !s.is_empty())
                            .map(|s| s.to_string())
                    })
                {
                    catalog_page.next_cursor = Some(format!("{next}:{session}"));
                } else {
                    catalog_page.next_cursor = Some(next);
                }
            }
            // Category/topic filtering is best-effort: the live landpage
            // ignores `select_items` until it returns `selector_rows` to key
            // on, so the default feed is served for every tab for now.
            let _ = (&category_id, &topic_id);
            Ok(to_page(catalog_page))
        })
    }

    fn suggest(&self, query: String) -> BoxFuture<'_, anyhow::Result<Vec<String>>> {
        Box::pin(async move {
            if query.trim().is_empty() {
                return Ok(Vec::new());
            }
            // Suggestions use `q` (not `query`) and the same guest identity, and
            // an empty body simply means "no suggestions".
            let guest = self.ensure_guest().await?;
            let pairs = vendor::suggest_params(&guest, now_ms(), &query, 10);
            let body = match self
                .signed_get_pairs("/reading/bookapi/search/suggest/v1/", &pairs, &guest)
                .await
            {
                Ok(body) => body,
                Err(_) => return Ok(Vec::new()),
            };
            Ok(suggest_from(&body).unwrap_or_default())
        })
    }

    fn ranking_boards(&self, outer: String) -> BoxFuture<'_, anyhow::Result<RankSelectorDto>> {
        Box::pin(async move {
            if let Some(cached) = self.cached_ranking_boards(&outer).await {
                return Ok(cached);
            }
            let guest = self.ensure_guest().await?;
            let pairs = vendor::short_rank_params(&guest, now_ms(), &outer, "", 0, &[], "");
            let body = self
                .signed_get_pairs("/reading/bookapi/bookmall/cell/change/v1/", &pairs, &guest)
                .await?;
            let selector = rank_selector_from(&body).map_err(engine_error_to_anyhow)?;
            let dto = RankSelectorDto {
                outer_selected_id: selector.outer_selected_id,
                outer: selector
                    .outer
                    .into_iter()
                    .map(|item| RankBoardDto {
                        id: item.id,
                        label: item.label,
                        selected: item.selected,
                    })
                    .collect(),
                inner: selector
                    .inner
                    .into_iter()
                    .map(|item| RankBoardDto {
                        id: item.id,
                        label: item.label,
                        selected: item.selected,
                    })
                    .collect(),
            };
            self.store_ranking_boards(&outer, &dto).await;
            Ok(dto)
        })
    }

    fn ranking(
        &self,
        board: String,
        sub_board: Option<String>,
        page: i32,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move {
            // The ranking page is a bookmall cell read; `board` selects the
            // outer content (`all` is the server default) and `sub_board`
            // selects the inner board (empty for the server default).
            let page = page.max(1);
            let sub = sub_board.as_deref().unwrap_or("");
            let key = (board.clone(), sub.to_string(), page);
            // A cached page also restores the continuation cursor: without it,
            // the next page would resume from a different offset/session and
            // repeat cards the UI already showed.
            let restored = {
                let cache = self.ranking_pages_cache.lock().await;
                match cache.get(&key) {
                    Some(entry) if entry.at.elapsed() < RANKING_PAGE_TTL => {
                        Some((entry.page.clone(), entry.cursor_after.clone()))
                    }
                    _ => None,
                }
            };
            if let Some((dto, cursor_after)) = restored {
                *self.rank_cursor.lock().await = RankCursor {
                    board: board.clone(),
                    sub_board: sub.to_string(),
                    next_offset: cursor_after.next_offset,
                    session_id: cursor_after.session_id,
                    seen: cursor_after.seen,
                };
                return Ok(dto);
            }
            // Bug 4: page 2+ must resume the board — the `next_offset` the
            // previous page echoed plus its `session_id` and the ids already
            // delivered (`filter_ids`) — instead of re-reading page 2 forever.
            let (offset, session_id, seen) = {
                let mut slot = self.rank_cursor.lock().await;
                if page == 1 || slot.board != board || slot.sub_board != sub {
                    *slot = RankCursor {
                        board: board.clone(),
                        sub_board: sub.to_string(),
                        ..RankCursor::default()
                    };
                }
                (slot.next_offset, slot.session_id.clone(), slot.seen.clone())
            };
            let guest = self.ensure_guest().await?;
            let pairs = vendor::short_rank_params(
                &guest,
                now_ms(),
                &board,
                sub,
                offset,
                &seen,
                &session_id,
            );
            let body = self
                .signed_get_pairs("/reading/bookapi/bookmall/cell/change/v1/", &pairs, &guest)
                .await?;
            let parsed = ranking_page(&body, page).map_err(engine_error_to_anyhow)?;
            let next_session = rank_session_from(&body);
            {
                let mut slot = self.rank_cursor.lock().await;
                // Only the cursor this page belongs to advances; an interleaved
                // board switch restarts its own sequence on its next page 1.
                if slot.board == board && slot.sub_board == sub {
                    slot.next_offset = parsed
                        .next_cursor
                        .as_deref()
                        .and_then(|raw| raw.parse::<i64>().ok())
                        .unwrap_or(offset + parsed.items.len() as i64);
                    if let Some(session) = next_session.filter(|session| !session.is_empty()) {
                        slot.session_id = session;
                    }
                    for card in &parsed.items {
                        if !card.id.is_empty() && !slot.seen.contains(&card.id) {
                            slot.seen.push(card.id.clone());
                        }
                    }
                }
            }
            let cursor_after = {
                let slot = self.rank_cursor.lock().await;
                RankCursorSnapshot {
                    next_offset: slot.next_offset,
                    session_id: slot.session_id.clone(),
                    seen: slot.seen.clone(),
                }
            };
            let dto = to_page(parsed);
            let mut cache = self.ranking_pages_cache.lock().await;
            cache.insert(
                key,
                CachedRankingPage {
                    page: dto.clone(),
                    cursor_after,
                    at: std::time::Instant::now(),
                },
            );
            evict_oldest_if_over(&mut cache, RANKING_PAGE_CACHE_LIMIT, |entry| entry.at);
            Ok(dto)
        })
    }

    fn start_stream_proxy(
        &self,
        video_id: String,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<ActiveStreamDto>> {
        Box::pin(async move {
            let key = StreamCacheKey::new(video_id.clone(), max_quality, supports_hevc, max_height);
            // Playback for anything but the preloaded stream invalidates it.
            self.cancel_preload_if_different(&key).await;
            let profile = DeviceCodecProfile {
                supports_hevc: key.supports_hevc,
                max_height: key.max_height,
            };
            // Fast path 1 — the episode is fully cached on disk: promote it
            // without a single network call.
            if let Some((backing, meta)) = self.video_cache().open_complete(&key.disk_key()).await {
                self.record_event(format!(
                    "start disk-hit ep={} total={}",
                    key.video_id, meta.total
                ))
                .await;
                self.prewarmed
                    .lock()
                    .await
                    .retain(|(entry_key, _)| entry_key != &key);
                let stream = self
                    .promote_stream(PrewarmedStream {
                        state: StreamState::from_disk_cache(backing, meta.total),
                        quality: meta.quality,
                    })
                    .await?;
                let dto = ActiveStreamDto {
                    token: stream.token.clone(),
                    local_url: stream.url.clone(),
                    quality: stream.quality.clone(),
                };
                self.streams
                    .lock()
                    .await
                    .insert(stream.token.clone(), stream);
                return Ok(dto);
            }
            // Fast path 2 — a live prewarm or an in-flight preload already
            // holds the (possibly partially cached) stream; promote it.
            let reuse = {
                let mut prewarmed = self.prewarmed.lock().await;
                prewarmed
                    .iter()
                    .position(|(entry_key, _)| entry_key == &key)
                    .and_then(|idx| prewarmed.remove(idx))
                    .map(|(_, entry)| entry)
            };
            let stream = match reuse {
                Some(entry) => {
                    self.record_event(format!("start promote prewarm ep={}", key.video_id))
                        .await;
                    self.promote_stream(entry).await?
                }
                None => {
                    self.record_event(format!("start COLD ep={}", key.video_id))
                        .await;
                    self.build_stream(&video_id, profile, max_quality).await?
                }
            };
            let dto = ActiveStreamDto {
                token: stream.token.clone(),
                local_url: stream.url.clone(),
                quality: stream.quality.clone(),
            };
            self.streams
                .lock()
                .await
                .insert(stream.token.clone(), stream);
            Ok(dto)
        })
    }

    /// Background-download the next episode into the disk cache so the
    /// fullscreen player can switch to it without touching the network.
    ///
    /// At most one preload runs at a time and it streams one 512 KiB chunk per
    /// fetch straight to `<key>.part` — nothing large is ever buffered in RAM
    /// and the model endpoint is only asked once (speculatively).
    ///
    /// The `ActivePreload` entry is registered BEFORE any network await and the
    /// whole setup (ladder → probe → writer → chunk loop) runs inside the
    /// spawned task, so a cancel — or a competing preload taking the slot —
    /// sees and aborts the setup too. Setup failures therefore cannot reach
    /// Dart as `Err`; the task fails quietly instead.
    fn preload_stream_proxy(
        &self,
        video_id: String,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let key = StreamCacheKey::new(video_id, max_quality, supports_hevc, max_height);
            // Already fully cached: nothing to download.
            if self
                .video_cache()
                .open_complete(&key.disk_key())
                .await
                .is_some()
            {
                self.record_event(format!("preload disk-hit ep={}", key.video_id))
                    .await;
                return Ok(());
            }
            let session = self.playback_session().await;
            // One slot lock covers "see the running preload, cancel it, take
            // its place" as a single step, so racing calls can never both run
            // setup and a later registration can no longer orphan an earlier
            // task.
            let mut slot = self.active_preload.lock().await;
            if let Some(active) = slot.as_ref() {
                // Already downloading this very stream.
                if active.keys.contains(&key) && !active.task.is_finished() {
                    return Ok(());
                }
                // A different stream owns the slot; per
                // `cancel_preload_if_different` semantics it loses it.
                active.cancel.store(true, Ordering::SeqCst);
                active.task.abort();
                slot.take();
            }
            // A session whose last primary came back empty or is in the
            // all-models-empty backoff window pauses instead of hammering the
            // model endpoint.
            if session.should_defer_prefetch(now_ms().max(0) as u64) || session.models_backed_off()
            {
                self.record_event(format!(
                    "preload SKIP defer/backoff ep={} defer={} backed_off={}",
                    key.video_id,
                    session.should_defer_prefetch(now_ms().max(0) as u64),
                    session.models_backed_off(),
                ))
                .await;
                return Ok(());
            }
            // Speculative: never register a fresh identity for a preload.
            let Some(engine) = RealEngine::shared() else {
                bail!("preload: engine not shared");
            };
            let cancel = Arc::new(AtomicBool::new(false));
            let task = tokio::spawn(engine.run_preload(key.clone(), Arc::clone(&cancel)));
            self.record_event(format!("preload spawn ep={}", key.video_id))
                .await;
            *slot = Some(ActivePreload {
                keys: vec![key],
                cancel,
                task,
            });
            Ok(())
        })
    }

    /// Abort the running background preload (if any).
    fn cancel_stream_preload(&self) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            self.cancel_active_preload().await;
            Ok(())
        })
    }

    fn prewarm_stream_proxy(
        &self,
        video_id: String,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let key = StreamCacheKey::new(video_id, max_quality, supports_hevc, max_height);
            if self
                .prewarmed
                .lock()
                .await
                .iter()
                .any(|(entry_key, _)| entry_key == &key)
            {
                return Ok(());
            }
            let profile = DeviceCodecProfile {
                supports_hevc: key.supports_hevc,
                max_height: key.max_height,
            };
            let session = self.playback_session().await;
            // A session whose last primary came back empty or is in the
            // all-models-empty backoff window pauses instead of hammering the
            // model endpoint.
            if session.should_defer_prefetch(now_ms().max(0) as u64) || session.models_backed_off()
            {
                return Ok(());
            }
            let speculative = self.device_identity().is_some();
            let prepared = self
                .prepare_stream_state(&key.video_id, profile, key.max_quality, speculative)
                .await?;
            let mut prewarmed = self.prewarmed.lock().await;
            if let Some(pos) = prewarmed
                .iter()
                .position(|(entry_key, _)| entry_key == &key)
            {
                prewarmed.remove(pos);
            }
            prewarmed.push_back((key, prepared));
            while prewarmed.len() > PREWARM_LIMIT {
                prewarmed.pop_front();
            }
            Ok(())
        })
    }

    /// Batch-prewarm a wave of episodes into the on-disk cache with ONE model
    /// request.
    ///
    /// Already-complete episodes are skipped, the remaining ids resolve
    /// through one `resolve_batch` POST, and every answered ladder downloads
    /// through the same tail the single preload uses (`download_prepared`),
    /// sequentially, inside one registered `active_preload` slot so
    /// `cancel_preload_if_different` sees the whole wave.
    fn preload_streams_proxy(
        &self,
        video_ids: Vec<String>,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            // Dedupe preserving order; an empty wave is a no-op.
            let mut unique: Vec<String> = Vec::new();
            for id in video_ids {
                if !id.is_empty() && !unique.contains(&id) {
                    unique.push(id);
                }
            }
            if unique.is_empty() {
                return Ok(());
            }
            let keys: Vec<StreamCacheKey> = unique
                .iter()
                .map(|video_id| {
                    StreamCacheKey::new(
                        video_id.clone(),
                        max_quality,
                        supports_hevc,
                        requested_height(max_quality, max_height),
                    )
                })
                .collect();

            // Skip episodes already fully cached: nothing to download.
            let mut pending: Vec<StreamCacheKey> = Vec::new();
            for key in keys {
                if self
                    .video_cache()
                    .open_complete(&key.disk_key())
                    .await
                    .is_some()
                {
                    self.record_event(format!("preload disk-hit ep={}", key.video_id))
                        .await;
                } else {
                    pending.push(key);
                }
            }
            if pending.is_empty() {
                return Ok(());
            }

            // A session whose last primary came back empty or is in the
            // all-models-empty backoff window pauses instead of hammering the
            // model endpoint (same gate as the single-episode preload).
            let session = self.playback_session().await;
            if session.should_defer_prefetch(now_ms().max(0) as u64) || session.models_backed_off()
            {
                self.record_event(format!(
                    "preload SKIP defer/backoff wave={}",
                    pending
                        .iter()
                        .map(|key| key.video_id.as_str())
                        .collect::<Vec<_>>()
                        .join(",")
                ))
                .await;
                return Ok(());
            }

            // Speculative unless there is no identity yet: a preload must
            // never rotate, but the first wave may register the session's
            // identity (same rule the single preload follows through
            // `ladder()`).
            let profile = DeviceCodecProfile {
                supports_hevc,
                max_height: requested_height(max_quality, max_height),
            };
            let identity = if self.device_identity().is_some() {
                session
                    .existing()
                    .ok_or_else(|| anyhow::anyhow!("preload batch: no registered identity"))?
            } else {
                session
                    .get_or_register(&self.client, &RequestScope::foreground())
                    .await?
            };
            let endpoints = Endpoints::from_base(&self.model_base());
            let resolver = PlaybackResolver::with_endpoints(&session, &self.client, endpoints);
            let scope = if self.device_identity().is_some() {
                RequestScope::speculative()
            } else {
                RequestScope::foreground()
            };
            // One model request at a time: a concurrent playback resolve
            // waits here instead of doubling the vendor rate-window spend.
            let ladders = {
                let _gate = self.resolve_gate.lock().await;
                resolver
                    .resolve_batch(
                        &scope,
                        &pending
                            .iter()
                            .map(|key| key.video_id.clone())
                            .collect::<Vec<_>>(),
                        &identity,
                        profile,
                        max_quality,
                    )
                    .await
                    .map_err(engine_error_to_anyhow)?
            };
            self.adopt_identity(&session);
            for (video_id, ladder) in &ladders {
                if let Some(ladder) = ladder {
                    self.store_ladder(video_id, ladder).await;
                }
            }

            // Keep only the ids the vendor answered; the rest are logged and
            // dropped — batch is opportunistic.
            let wave: Vec<(StreamCacheKey, redfruit_engine::playback::StreamLadder)> = pending
                .into_iter()
                .filter_map(|key| match ladders.get(&key.video_id) {
                    Some(Some(ladder)) => Some((key, ladder.clone())),
                    Some(None) => {
                        eprintln!("redfruit: preload batch: no model for {}", key.video_id);
                        None
                    }
                    None => None,
                })
                .collect();
            if wave.is_empty() {
                self.record_event("preload batch: vendor answered no models".to_string())
                    .await;
                return Ok(());
            }

            let Some(engine) = RealEngine::shared() else {
                bail!("preload: engine not shared");
            };
            let cancel = Arc::new(AtomicBool::new(false));
            let task = tokio::spawn(engine.run_batch_preload(wave.clone(), Arc::clone(&cancel)));
            let ids = wave
                .iter()
                .map(|(key, _)| key.video_id.as_str())
                .collect::<Vec<_>>()
                .join(",");
            self.record_event(format!("preload batch spawn eps={ids}"))
                .await;
            // One slot covers the whole wave: a competing preload cancels it,
            // and starting playback for any wave member keeps it running.
            let mut slot = self.active_preload.lock().await;
            if let Some(active) = slot.as_ref() {
                let overlap = active
                    .keys
                    .iter()
                    .any(|active_key| wave.iter().any(|(key, _)| active_key == key));
                if overlap && !active.task.is_finished() {
                    return Ok(());
                }
                active.cancel.store(true, Ordering::SeqCst);
                active.task.abort();
                slot.take();
            }
            *slot = Some(ActivePreload {
                keys: wave.iter().map(|(key, _)| key.clone()).collect(),
                cancel,
                task,
            });
            Ok(())
        })
    }

    fn stop_stream_proxy(&self, token: String) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let stream = self.streams.lock().await.remove(&token);
            if stream.is_none() {
                bail!("no active stream for token");
            }
            self.slots.stop(&token);
            Ok(())
        })
    }

    fn image_proxy_url(&self, raw_https_url: String) -> BoxFuture<'_, anyhow::Result<String>> {
        Box::pin(async move {
            let parsed = reqwest::Url::parse(&raw_https_url)
                .map_err(|_| anyhow::anyhow!("image url is not absolute: {raw_https_url}"))?;
            if !matches!(parsed.scheme(), "http" | "https") {
                bail!("unsupported image scheme {}", parsed.scheme());
            }
            let proxy = self.image_proxy().await?;
            Ok(proxy.url_for(&raw_https_url))
        })
    }

    fn start_phone_input(
        &self,
        lan_ipv4: String,
    ) -> BoxFuture<'_, anyhow::Result<PhoneInputSessionDto>> {
        Box::pin(async move {
            let lan_ipv4 = lan_ipv4.trim();
            let mut slot = self.phone.lock().await;
            // A phone bookmark carries this URL; rebuilding the UI must not
            // restart the listener on a different port or invalidate it.
            if let Some(existing) = slot.as_ref() {
                if existing.lan_ipv4 == lan_ipv4 {
                    return Ok(PhoneInputSessionDto {
                        token: existing.token.clone(),
                        url: existing.url.clone(),
                    });
                }
            }
            if let Some(previous) = slot.take() {
                previous.stop().await;
            }
            let session = PhoneInput::start(lan_ipv4).await?;
            let dto = PhoneInputSessionDto {
                token: session.token.clone(),
                url: session.url.clone(),
            };
            *slot = Some(session);
            Ok(dto)
        })
    }

    fn poll_phone_input(
        &self,
        token: String,
    ) -> BoxFuture<'_, anyhow::Result<Option<PhoneInputPollDto>>> {
        Box::pin(async move {
            let slot = self.phone.lock().await;
            let session = slot.as_ref().context("no phone input session")?;
            if session.token != token {
                bail!("phone input token does not match the active session");
            }
            Ok(session.poll())
        })
    }

    fn publish_phone_results(
        &self,
        token: String,
        seq: u32,
        items: Vec<PhoneResultItemDto>,
        error: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<bool>> {
        Box::pin(async move {
            let slot = self.phone.lock().await;
            let session = slot.as_ref().context("no phone input session")?;
            if session.token != token {
                bail!("phone input token does not match the active session");
            }
            Ok(session.publish_results(seq, items, error).await)
        })
    }

    fn stop_phone_input(&self) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let session = self.phone.lock().await.take();
            match session {
                Some(session) => {
                    session.stop().await;
                    Ok(())
                }
                None => Ok(()),
            }
        })
    }

    fn comments(
        &self,
        series_id: String,
        episode_id: String,
        cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CommentPageDto>> {
        Box::pin(async move {
            let body = redfruit_engine::social::comments::app_comment_body(
                &series_id,
                &episode_id,
                cursor.as_deref().unwrap_or(""),
            );
            let page = match self.commentapi_post(&episode_id, "4", "18", &body).await {
                Ok(body) => {
                    app_comments(&series_id, &episode_id, &body, 1).map_err(engine_error_to_anyhow)
                }
                // The app-comment endpoint is anonymous but not always reachable;
                // the SSR player page carries the same thread.
                Err(primary) => match self.ssr_comments(&series_id, &episode_id).await {
                    Ok(page) => Ok(page),
                    Err(_) => Err(primary),
                },
            }?;
            Ok(CommentPageDto {
                comments: page
                    .comments
                    .into_iter()
                    .map(|comment| CommentDto {
                        id: comment.id,
                        user_name: comment.author,
                        text: comment.content,
                        likes: comment.likes,
                        created_at_ms: comment.created_at_ms,
                    })
                    .collect(),
                next_cursor: page.next_cursor,
                at_end: !page.has_more,
            })
        })
    }

    fn timed_danmaku(
        &self,
        series_id: String,
        episode_id: String,
        start_ms: u64,
        duration_ms: u64,
        _cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<DanmakuWindowDto>> {
        Box::pin(async move {
            let body = redfruit_engine::social::comments::timed_danmaku_body(
                &series_id,
                &episode_id,
                start_ms,
                duration_ms,
            );
            let text = self
                .commentapi_post(&episode_id, "601", "1000", &body)
                .await?;
            let window = timed_danmaku(&series_id, &episode_id, start_ms, duration_ms, &text, 1)
                .map_err(engine_error_to_anyhow)?;
            Ok(DanmakuWindowDto {
                items: window
                    .items
                    .into_iter()
                    .map(|item| DanmakuDto {
                        id: item.id,
                        text: item.text,
                        at_ms: item.time_ms,
                        color: Some(item.color),
                    })
                    .collect(),
                // The danmaku cursor is a wall-clock position, not an opaque token.
                next_cursor: Some(window.next_query_ms.to_string()),
                at_end: window.at_end,
            })
        })
    }

    fn account_profile(
        &self,
        credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<AccountProfileDto>> {
        Box::pin(async move {
            let credentials = CloudCredentials::parse(&credentials_json)?;
            let body = self
                .signed_cloud_get("/reading/user/info/v1/", &[], &credentials)
                .await?;
            let profile = parse_cloud_profile(&body)?;
            if profile.biz_user_id.is_empty() {
                bail!("AccountNotProvisioned: log in once in the official App first");
            }
            Ok(AccountProfileDto {
                user_id: if profile.user_id.is_empty() {
                    profile.biz_user_id
                } else {
                    profile.user_id
                },
                name: profile.name,
                avatar_url: profile.avatar_url,
            })
        })
    }

    fn cloud_favorites(
        &self,
        credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<SeriesCardDto>>> {
        Box::pin(async move {
            let credentials = CloudCredentials::parse(&credentials_json)?;
            let body = self
                .signed_cloud_get(
                    "/reading/bookapi/bookshelf/video/info/v1/",
                    &[],
                    &credentials,
                )
                .await?;
            let normalized = normalize_cloud_favorites(&body)?;
            let mut items = parse_favorites(&normalized).map_err(engine_error_to_anyhow)?;
            items.sort_by_key(|left| std::cmp::Reverse(left.progress_ms));
            // The parser orders by collect_time; retain that order while
            // defensively keeping only the newest (first) copy of an id.
            let mut seen = BTreeSet::new();
            Ok(items
                .into_iter()
                .map(cloud_series_to_card)
                .filter(|card| seen.insert(card.id.clone()))
                .collect())
        })
    }

    fn cloud_history(
        &self,
        credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<CloudProgressDto>>> {
        Box::pin(async move {
            let credentials = CloudCredentials::parse(&credentials_json)?;
            let body = self
                .signed_cloud_get(
                    "/reading/bookapi/read_progress/list/v1/",
                    &[("book_types", "2".to_string()), ("limit", "50".to_string())],
                    &credentials,
                )
                .await?;
            let normalized = normalize_cloud_history(&body)?;
            let mut rows = parse_history(&normalized).map_err(engine_error_to_anyhow)?;
            for row in &mut rows {
                // The cloud API is one-based; the Dart/UI boundary is zero-based.
                row.vid_index = row.vid_index.saturating_sub(1);
            }

            let mut seen = BTreeSet::new();
            let mut ids = Vec::new();
            for row in &rows {
                if (row.title.is_empty() || row.cover_url.is_empty())
                    && is_numeric_series_id(&row.book_id)
                    && seen.insert(row.book_id.clone())
                {
                    ids.push(row.book_id.clone());
                }
            }
            let metadata = self.cloud_metadata(&credentials, ids).await;

            let mut out: Vec<CloudProgressDto> = Vec::with_capacity(rows.len());
            for row in rows {
                let mut title = row.title.clone();
                let mut cover_url = row.cover_url.clone();
                if let Some(detail) = metadata.get(&row.book_id) {
                    if title.is_empty() {
                        title = detail.title.clone();
                    }
                    if cover_url.is_empty() {
                        cover_url = detail.cover_url.clone();
                    }
                }
                out.push(CloudProgressDto {
                    series_id: row.book_id,
                    episode_id: row.item_id,
                    vid_index: row.vid_index,
                    current_play_ms: row.current_play_time,
                    total_ms: row.current_total_time,
                    progress_rate: if row.current_total_time == 0 {
                        0.0
                    } else {
                        row.current_play_time as f64 / row.current_total_time as f64
                    },
                    read_timestamp_ms: row.read_timestamp_ms as i64,
                    title,
                    cover_url,
                });
            }
            Ok(out)
        })
    }

    fn cloud_reservations(
        &self,
        credentials_json: String,
        online: bool,
    ) -> BoxFuture<'_, anyhow::Result<Vec<SeriesCardDto>>> {
        Box::pin(async move {
            let credentials = CloudCredentials::parse(&credentials_json)?;
            let body = self
                .signed_cloud_get(
                    "/reading/user/subscribe/list/v0/",
                    &[
                        ("offset", "0".to_string()),
                        ("limit", "20".to_string()),
                        ("is_online", if online { "1" } else { "0" }.to_string()),
                        ("tab_type", "13".to_string()),
                        ("subscribe_order_type", "0".to_string()),
                        ("swipe_type", "0".to_string()),
                        ("need_calendar_schema", "false".to_string()),
                        ("subscribe_offset", "0".to_string()),
                    ],
                    &credentials,
                )
                .await?;
            let normalized = normalize_cloud_reservations(&body)?;
            let items = parse_reservations(&normalized, online).map_err(engine_error_to_anyhow)?;
            let mut cards: Vec<SeriesCardDto> =
                items.into_iter().map(cloud_series_to_card).collect();
            for card in &mut cards {
                card.upcoming |= !online;
            }

            let mut seen = BTreeSet::new();
            let mut ids = Vec::new();
            for card in &cards {
                if is_numeric_series_id(&card.id) && seen.insert(card.id.clone()) {
                    ids.push(card.id.clone());
                }
            }
            let metadata = self.cloud_metadata(&credentials, ids).await;
            for card in &mut cards {
                let Some(detail) = metadata.get(&card.id) else {
                    continue;
                };
                if card.title.is_empty() {
                    card.title = detail.title.clone();
                }
                if card.cover_url.is_empty() {
                    card.cover_url = detail.cover_url.clone();
                }
                if detail.episode_count > 0 {
                    card.episode_count = detail.episode_count;
                    if card.badge.is_empty() {
                        card.badge = format!("全 {} 集", detail.episode_count);
                    }
                }
            }
            Ok(cards)
        })
    }

    fn set_cloud_favorite(
        &self,
        credentials_json: String,
        series_id: String,
        add: bool,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let credentials = CloudCredentials::parse(&credentials_json)?;
            numeric_series_id(&series_id)?;
            let mut entry = serde_json::json!({
                "book_id": series_id,
                "book_type": 2,
                "modify_time": now_ms().max(0),
                "video_shelf_operate_type": if add { 0 } else { 1 },
            });
            if !add {
                entry
                    .as_object_mut()
                    .expect("favourite entry is an object")
                    .insert("group_name".into(), "".into());
            }
            let payload = serde_json::json!({
                "is_cancelled": false,
                "update_bookshelf_video_list": [entry],
                "shark_extra": {
                    "enter_from": "MainFragmentActivity",
                    "previous_page": "",
                    "page_list": "MainFragmentActivity",
                    "is_active_behavior": "true",
                    "inactive_type": "0",
                },
            })
            .to_string();
            self.signed_cloud_post(
                "/reading/bookapi/bookshelf/video/update/v1/",
                &[],
                &credentials,
                &payload,
            )
            .await?;
            Ok(())
        })
    }

    fn reserve_upcoming(
        &self,
        credentials_json: String,
        series_id: String,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let credentials = CloudCredentials::parse(&credentials_json)?;
            let item_id = numeric_series_id(&series_id)?;
            let payload = serde_json::json!({
                "item_id": item_id,
                "item_type": 3,
                "op_type": 1,
                "subscribe_source": 0,
            })
            .to_string();
            let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
            encoder.write_all(payload.as_bytes())?;
            let compressed = encoder.finish()?;
            self.signed_cloud_post_bytes(
                "/reading/bookapi/search/uncover_subscribe/v1/",
                &[],
                &credentials,
                &compressed,
                true,
            )
            .await?;
            Ok(())
        })
    }

    fn upload_cloud_progress(
        &self,
        credentials_json: String,
        progress: CloudProgressDto,
        episode_count: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let credentials = CloudCredentials::parse(&credentials_json)?;
            // `vid_index` is one-based upstream (CloudAccount.kt:336-361).
            let payload = serde_json::json!({
                "books": [{
                    "book_id": progress.series_id,
                    "item_id": progress.episode_id,
                    "vid_index": progress.vid_index.saturating_add(1),
                    "current_play_time": progress.current_play_ms,
                    "current_total_time": progress.total_ms,
                    "episode_count": episode_count,
                    "read_timestamp_ms": progress.read_timestamp_ms,
                    "book_type": 2,
                    "progress_rate": progress.progress_rate.to_string(),
                    "player_cumulative_total_duration": progress.current_play_ms,
                }],
                "write_mode": 1,
            })
            .to_string();
            self.signed_cloud_post(
                "/reading/bookapi/read_progress/upload/v1/",
                &[],
                &credentials,
                &payload,
            )
            .await?;
            Ok(())
        })
    }

    fn reset_device_identity(&self) -> BoxFuture<'_, anyhow::Result<String>> {
        Box::pin(async move {
            let registered = redfruit_engine::identity::register::register_at(
                &self.client,
                &self.device_url(),
                &self.device_snapshot(),
                now_ms(),
                &random_bytes(),
            )
            .await
            .map_err(engine_error_to_anyhow)?;
            {
                let mut device = self.device.write().expect("device lock");
                device.insert("device_id".into(), registered.device_id.clone());
                device.insert("install_id".into(), registered.install_id);
            }
            // The playback session caches the old identity; rebuild it.
            self.forget_playback_session().await;
            // Any stream proxied under the old identity is no longer usable.
            self.cancel_active_preload().await;
            self.slots.clear();
            self.streams.lock().await.clear();
            self.prewarmed.lock().await.clear();
            self.stream_models.lock().await.clear();
            self.detail_cache.lock().await.clear();
            self.ranking_boards_cache.lock().await.clear();
            self.discover_cache.lock().await.clear();
            self.ranking_pages_cache.lock().await.clear();
            self.close_stream_listener().await;
            Ok(registered.device_id)
        })
    }
}

fn evict_oldest_if_over<K: Ord + Clone, T>(
    cache: &mut BTreeMap<K, T>,
    limit: usize,
    timestamp: impl Fn(&T) -> std::time::Instant,
) {
    while cache.len() > limit {
        let Some(oldest) = cache
            .iter()
            .min_by_key(|(_, entry)| timestamp(entry))
            .map(|(id, _)| id.clone())
        else {
            break;
        };
        cache.remove(&oldest);
    }
}

fn urlencode(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for byte in raw.as_bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(*byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

/// Honour both knobs the callers pass: a quality cap and a height cap.
fn requested_height(max_quality: i32, max_height: u32) -> u32 {
    let quality = if max_quality > 0 {
        max_quality as u32
    } else {
        u32::MAX
    };
    quality.min(max_height).min(2160)
}

struct CloudMetadata {
    title: String,
    cover_url: String,
    episode_count: u32,
}

fn is_numeric_series_id(value: &str) -> bool {
    !value.is_empty() && value.bytes().all(|byte| byte.is_ascii_digit())
}

fn numeric_series_id(value: &str) -> anyhow::Result<u64> {
    if !is_numeric_series_id(value) {
        bail!("series id must contain decimal digits only");
    }
    value
        .parse::<u64>()
        .context("series id is outside the supported numeric range")
}

/// Parse every row returned by the single batched cloud `multi-detail` read.
/// Invalid/deleted rows are skipped without discarding metadata for the others.
fn cloud_metadata_from(body: &str) -> BTreeMap<String, CloudMetadata> {
    let Ok(root) = serde_json::from_str::<serde_json::Value>(body) else {
        return BTreeMap::new();
    };
    let data = root.get("data").unwrap_or(&root);
    let rows: Vec<&serde_json::Value> = match data {
        serde_json::Value::Array(rows) => rows.iter().collect(),
        serde_json::Value::Object(_) => vec![data],
        _ => Vec::new(),
    };
    let mut metadata = BTreeMap::new();
    for row in rows {
        let looks_like_app_book =
            row.get("book_name").is_some() || row.get("original_book_name").is_some();
        let wrapped = if looks_like_app_book {
            serde_json::json!({"code": 0, "data": [row]})
        } else {
            let mut object = row.as_object().cloned().unwrap_or_default();
            object.entry("code").or_insert_with(|| 0.into());
            serde_json::Value::Object(object)
        };
        let Ok(detail) = detail_merge(&wrapped.to_string()) else {
            continue;
        };
        let row_id = ["series_id", "book_id", "id"]
            .iter()
            .find_map(|key| {
                row.get(*key).and_then(|value| match value {
                    serde_json::Value::String(value) => Some(value.clone()),
                    serde_json::Value::Number(value) => Some(value.to_string()),
                    _ => None,
                })
            })
            .unwrap_or_default();
        let id = if row_id.is_empty() { detail.id } else { row_id };
        if id.is_empty() {
            continue;
        }
        metadata.insert(
            id,
            CloudMetadata {
                title: detail.title,
                cover_url: detail.cover_url,
                episode_count: detail.total_episodes,
            },
        );
    }
    metadata
}

fn cloud_series_to_card(series: redfruit_engine::social::account::CloudSeries) -> SeriesCardDto {
    SeriesCardDto {
        id: series.id,
        title: series.title,
        cover_url: series.cover_url,
        ..Default::default()
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Parse `bytes 0-1023/5000000` into `(start, end, total)`; missing parts stay
/// `None` (`bytes 0-1023/*`).
fn parse_content_range(value: &str) -> Option<(u64, Option<u64>, Option<u64>)> {
    let rest = value.trim().strip_prefix("bytes")?.trim();
    let (range, total) = rest.split_once('/')?;
    let (start, end) = range.split_once('-')?;
    Some((
        start.trim().parse().ok()?,
        end.trim().parse().ok(),
        total.trim().parse().ok(),
    ))
}

fn random_bytes() -> [u8; 32] {
    use rand::RngCore;
    let mut bytes = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut bytes);
    bytes
}
