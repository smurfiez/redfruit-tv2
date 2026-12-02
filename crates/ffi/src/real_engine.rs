// SPDX-License-Identifier: GPL-3.0-only
//! `EngineApi` implementation backed by `redfruit_engine`.
//!
//! Only operations the engine can serve end-to-end today are wired: catalog
//! fetch+parse, detail, related, producer, stream resolution, QR login and
//! diagnostics. Everything else fails with an explicit "not wired" error rather
//! than returning fabricated or empty data.

use std::collections::{BTreeMap, VecDeque};
use std::sync::{Arc, RwLock};

use anyhow::{bail, Context};
use redfruit_engine::catalog::home::{
    categories_from, cell_flow_from, discover_page, home_cell_feed, CellFlow, CELL_CHANGE_PATH,
    TAB_PATH,
};
use redfruit_engine::catalog::ranking::{rank_selector_from, ranking_page};
use redfruit_engine::catalog::suggest::suggest_from;
use redfruit_engine::catalog::vendor;
use redfruit_engine::catalog::{detail_merge, home_feed, search_feed, CatalogHosts};
use redfruit_engine::crypto::media_crypto::{prepare, Prepared};
use redfruit_engine::error::EngineError;
use redfruit_engine::http::{build_http_client, HttpClient};
use redfruit_engine::identity::device::{
    parse as parse_registered, DeviceIdentity, DeviceStore, MemoryDeviceStore, Registered,
};
use redfruit_engine::identity::session::PlaybackDeviceSession;
use redfruit_engine::local_srv::{StreamSlots, StreamState};
use redfruit_engine::playback::endpoint::{Endpoints, PRIMARY_MODEL_HOST};
use redfruit_engine::playback::{
    marked_label, select as select_rendition, DeviceCodecProfile, PlaybackResolver, Rendition,
};
use redfruit_engine::scope::RequestScope;
use redfruit_engine::social::account::{
    favorites as parse_favorites, history as parse_history, profile as parse_profile, qr_begin_at,
    qr_poll_at, reservations as parse_reservations, QrStatus,
};
use redfruit_engine::social::comments::{app_comments, timed_danmaku};

use crate::local::{stream_server, ImageProxy, PhoneInput, Server};

use crate::dto::*;
use crate::engine::{BoxFuture, EngineApi};

const REQUEST_TIMEOUT_MS: u64 = 8_000;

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

/// One resolved rendition ladder plus the instant it was fetched.
struct CachedLadder {
    ladder: redfruit_engine::playback::StreamLadder,
    at: std::time::Instant,
}

/// Reuse a resolved ladder for this long. Home preview → player and the
/// player's next-episode prewarm both land inside it.
const LADDER_TTL: std::time::Duration = std::time::Duration::from_secs(300);
/// Bound the ladder cache so a long session cannot grow it without limit.
const LADDER_CACHE_LIMIT: usize = 24;

const PREWARM_LIMIT: usize = 2;

/// The live engine: one HTTP client, one upstream base and the cached device id.
pub struct RealEngine {
    client: HttpClient,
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
    prewarmed: tokio::sync::Mutex<VecDeque<(String, PrewarmedStream)>>,
    /// Resolved ladders, keyed by episode id, reused instead of re-asking the
    /// vendor (whose playback-model endpoint throttles per client).
    stream_models: tokio::sync::Mutex<BTreeMap<String, CachedLadder>>,
    /// Serialises model resolution so concurrent callers share one request.
    resolve_gate: tokio::sync::Mutex<()>,
    playback: tokio::sync::Mutex<Option<Arc<PlaybackDeviceSession>>>,
    phone: tokio::sync::Mutex<Option<PhoneInput>>,
    /// Continuation context of the current feed (`RecommendationFeed.cellFlow`).
    feed_flow: tokio::sync::Mutex<Option<CellFlow>>,
    /// Vendor paging state: cards delivered so far and the ids to filter out.
    feed_cursor: tokio::sync::Mutex<FeedCursor>,
    /// `install_id` / `ttreq` / `store-region` cookie string from registration.
    catalog_cookie: RwLock<String>,
    /// Anonymous guest identity the search endpoints validate, registered lazily.
    guest: tokio::sync::Mutex<Option<BTreeMap<String, String>>>,
}

/// Paging state for the single-column feed.
#[derive(Default)]
struct FeedCursor {
    offset: i64,
    seen: Vec<String>,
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
            stream_models: tokio::sync::Mutex::new(BTreeMap::new()),
            resolve_gate: tokio::sync::Mutex::new(()),
            playback: tokio::sync::Mutex::new(None),
            phone: tokio::sync::Mutex::new(None),
            feed_flow: tokio::sync::Mutex::new(None),
            feed_cursor: tokio::sync::Mutex::new(FeedCursor::default()),
            catalog_cookie: RwLock::new(String::new()),
            guest: tokio::sync::Mutex::new(None),
        })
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

    fn url(&self, path: &str) -> String {
        format!("{}{}", self.api_base().trim_end_matches('/'), path)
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

    async fn get(&self, url: &str) -> anyhow::Result<String> {
        let scope = RequestScope::foreground();
        let body = scope
            .sign_and_fetch(&self.client, url, None)
            .await
            .map_err(engine_error_to_anyhow)?;
        if body.trim().is_empty() {
            return Err(engine_error_to_anyhow(EngineError::EmptyResponse));
        }
        Ok(body)
    }

    fn device_snapshot(&self) -> BTreeMap<String, String> {
        self.device.read().expect("device lock").clone()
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
        let root = {
            let configured = self.cache_dir.read().expect("cache dir lock").clone();
            if configured.is_empty() {
                std::env::temp_dir().join("redfruit-cache")
            } else {
                std::path::PathBuf::from(configured)
            }
        };
        let proxy = Arc::new(ImageProxy::start(self.client.clone(), &root).await?);
        *slot = Some(proxy.clone());
        Ok(proxy)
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
        // One model request at a time: a concurrent caller for the same episode
        // waits here, then finds the cached ladder instead of asking again.
        let _gate = self.resolve_gate.lock().await;
        if let Some(cached) = self.cached_ladder(video_id).await {
            return Ok(cached);
        }
        let session = self.playback_session().await;
        let endpoints = Endpoints::from_base(&self.model_base());
        let resolver = PlaybackResolver::with_endpoints(&session, &self.client, endpoints);
        let scope = if speculative {
            RequestScope::speculative()
        } else {
            RequestScope::foreground()
        };
        let ladder = resolver
            .resolve(&scope, video_id, profile, max_quality, speculative)
            .await
            .map_err(engine_error_to_anyhow)?;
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

    async fn store_ladder(
        &self,
        video_id: &str,
        ladder: &redfruit_engine::playback::StreamLadder,
    ) {
        let mut cache = self.stream_models.lock().await;
        cache.insert(
            video_id.to_string(),
            CachedLadder {
                ladder: ladder.clone(),
                at: std::time::Instant::now(),
            },
        );
        while cache.len() > LADDER_CACHE_LIMIT {
            let Some(oldest) = cache
                .iter()
                .min_by_key(|(_, entry)| entry.at)
                .map(|(id, _)| id.clone())
            else {
                break;
            };
            cache.remove(&oldest);
        }
    }

    /// Probe the header region of a rendition and prepare it for streaming.
    ///
    /// Only the bytes [`prepare`] needs are buffered (`ftyp` + `moov`), never the
    /// whole file: the stream proxy pulls the rest in ranges and keeps a bounded
    /// 3 MiB sliding cache.
    async fn probe_source(&self, rendition: &Rendition) -> anyhow::Result<(Prepared, u64)> {
        let key = rendition.key();
        let mut probe = HEADER_PROBE_START;
        loop {
            let (bytes, total) = self.probe_range(&rendition.url, probe).await?;
            match prepare(&bytes, key.as_ref()) {
                Ok(prepared) => return Ok((prepared, total)),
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
    async fn probe_range(&self, url: &str, len: u64) -> anyhow::Result<(Vec<u8>, u64)> {
        let response = self
            .client
            .get(url)
            .header(
                reqwest::header::RANGE,
                format!("bytes=0-{}", len.saturating_sub(1)),
            )
            .send()
            .await
            .context("cannot reach the playback source")?;
        if !response.status().is_success() {
            bail!("playback source answered HTTP {}", response.status());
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
            return Ok(server.clone());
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
        let (prepared, total) = self.probe_source(selected).await?;
        Ok(PrewarmedStream {
            state: StreamState::new(
                prepared,
                selected.key(),
                selected.url.clone(),
                selected.backup_url.clone(),
                total,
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

    /// Account cookie from the credentials blob the QR flow handed out.
    fn cookie(credentials_json: &str) -> anyhow::Result<String> {
        if let Ok(value) = serde_json::from_str::<serde_json::Value>(credentials_json) {
            if let Some(cookie) = value.get("cookie").and_then(|v| v.as_str()) {
                if !cookie.is_empty() {
                    return Ok(cookie.to_string());
                }
            }
        }
        let trimmed = credentials_json.trim();
        if trimmed.contains('=') && !trimmed.starts_with('{') {
            return Ok(trimmed.to_string());
        }
        bail!("account credentials carry no cookie — sign in again")
    }

    async fn cloud_get(&self, path: &str, cookie: &str) -> anyhow::Result<String> {
        let url = self.url(path);
        let headers = [("Cookie".to_string(), cookie.to_string())];
        let fetch = RequestScope::foreground()
            .sign_and_fetch_with(&self.client, &url, None, &headers)
            .await
            .map_err(engine_error_to_anyhow)?;
        if fetch.text.trim().is_empty() {
            bail!("upstream returned an empty body for {url}");
        }
        Ok(fetch.text)
    }

    async fn cloud_post(&self, path: &str, cookie: &str, payload: &str) -> anyhow::Result<String> {
        let url = self.url(path);
        let headers = [("Cookie".to_string(), cookie.to_string())];
        let fetch = RequestScope::foreground()
            .sign_and_fetch_with(&self.client, &url, Some(payload), &headers)
            .await
            .map_err(engine_error_to_anyhow)?;
        Ok(fetch.text)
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
            if page == 1 {
                // A fresh first screen restarts the continuation context.
                *self.feed_flow.lock().await = None;
                let mut slot = self.feed_cursor.lock().await;
                slot.offset = 0;
                slot.seen.clear();
            }
            let flow = self.feed_flow.lock().await.clone();
            let (offset, seen) = {
                let slot = self.feed_cursor.lock().await;
                (slot.offset, slot.seen.clone())
            };
            let session = cursor.unwrap_or_default();
            // The recommendation feed must stay anonymous: sending the vendor's
            // static `device_id`/`iid` makes it answer `110 ILLEGAL_ACCESS`
            // (`RecommendationFeed.kt:213`). Only a *registered* identity may be
            // attached here, which is the empty map until registration is wired.
            let identity = BTreeMap::new();
            let params = match flow.as_ref() {
                Some(flow) => vendor::cell_change_params(&identity, now_ms(), offset, flow, &seen),
                None => vendor::tab_params(&identity, now_ms(), offset, &session),
            };
            let base = match flow {
                Some(_) => CELL_CHANGE_PATH,
                None => TAB_PATH,
            };
            let path = format!("{base}?{}", vendor::encode_query(&params));
            let headers = vendor::catalog_headers(&self.catalog_extra_headers());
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
                slot.offset = slot.offset.saturating_add(parsed.items.len() as i64);
                for card in &parsed.items {
                    if !card.id.is_empty() && !slot.seen.contains(&card.id) {
                        slot.seen.push(card.id.clone());
                    }
                }
            }
            Ok(to_page(parsed))
        })
    }

    fn search(&self, query: String, page: i32) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move {
            // `/search/tab/v` validates the guest identity and the full device
            // fingerprint; without them it answers `100103 PARAM_INVALID`.
            let guest = self.ensure_guest().await?;
            let pairs = vendor::search_params(
                &guest,
                now_ms(),
                &query,
                20,
                i64::from(page.max(1) - 1) * 20,
                "11",
            );
            let body = self
                .signed_get_pairs("/reading/bookapi/search/tab/v", &pairs, &guest)
                .await?;
            search_feed(&body)
                .map(to_page)
                .map_err(engine_error_to_anyhow)
        })
    }

    fn series_detail(&self, series_id: String) -> BoxFuture<'_, anyhow::Result<SeriesDetailDto>> {
        Box::pin(async move {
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
            Ok(to_detail(detail))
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
            let session = qr_begin_at(&self.client, &self.passport_base())
                .await
                .map_err(engine_error_to_anyhow)?;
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
            let status = qr_poll_at(&self.client, &self.passport_base(), &session_token)
                .await
                .map_err(engine_error_to_anyhow)?;
            Ok(qr_state(status))
        })
    }

    fn diagnostics_snapshot(&self) -> BoxFuture<'_, anyhow::Result<DiagnosticsDto>> {
        Box::pin(async move {
            let cache_bytes = {
                let slot = self.image.lock().await;
                match slot.as_ref() {
                    Some(proxy) => proxy.bytes_on_disk().await,
                    None => 0,
                }
            };
            Ok(DiagnosticsDto {
                device_id: self.device_id(),
                app_version: env!("CARGO_PKG_VERSION").to_string(),
                cache_bytes,
                active_streams: self.streams.lock().await.len() as u32,
            })
        })
    }

    fn clear_image_cache(&self) -> BoxFuture<'_, anyhow::Result<u64>> {
        Box::pin(async move {
            let slot = self.image.lock().await;
            match slot.as_ref() {
                Some(proxy) => Ok(proxy.clear().await),
                // No proxy has run yet, so nothing was ever written.
                None => Ok(0),
            }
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
            let body = vendor::short_filter_body(offset, 18, &session_id);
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
            let guest = self.ensure_guest().await?;
            let pairs = vendor::short_rank_params(&guest, now_ms(), &outer, "", 0, &[], "");
            let body = self
                .signed_get_pairs("/reading/bookapi/bookmall/cell/change/v1/", &pairs, &guest)
                .await?;
            let selector = rank_selector_from(&body).map_err(engine_error_to_anyhow)?;
            Ok(RankSelectorDto {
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
            })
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
            let guest = self.ensure_guest().await?;
            let pairs = vendor::short_rank_params(
                &guest,
                now_ms(),
                &board,
                sub_board.as_deref().unwrap_or(""),
                i64::from(page.max(1) - 1) * 20,
                &[],
                "",
            );
            let body = self
                .signed_get_pairs("/reading/bookapi/bookmall/cell/change/v1/", &pairs, &guest)
                .await?;
            ranking_page(&body, page)
                .map(to_page)
                .map_err(engine_error_to_anyhow)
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
            let height = requested_height(max_quality, max_height);
            let profile = DeviceCodecProfile {
                supports_hevc,
                max_height: height,
            };
            // A prewarmed stream is already decrypted; promote it into a live
            // slot instead of preparing the same episode twice.
            let reuse = {
                let mut prewarmed = self.prewarmed.lock().await;
                prewarmed
                    .iter()
                    .position(|(id, _)| id == &video_id)
                    .and_then(|idx| prewarmed.remove(idx))
                    .map(|(_, entry)| entry)
            };
            let stream = match reuse {
                Some(entry) => self.promote_stream(entry).await?,
                None => self.build_stream(&video_id, profile, max_quality).await?,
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

    fn prewarm_stream_proxy(
        &self,
        video_id: String,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            if self
                .prewarmed
                .lock()
                .await
                .iter()
                .any(|(id, _)| id == &video_id)
            {
                return Ok(());
            }
            let height = requested_height(max_quality, max_height);
            let profile = DeviceCodecProfile {
                supports_hevc,
                max_height: height,
            };
            let session = self.playback_session().await;
            // A session whose last primary came back empty or is in the
            // all-models-empty backoff window pauses instead of hammering the
            // model endpoint.
            if session.should_defer_prefetch(now_ms().max(0) as u64)
                || session.models_backed_off()
            {
                return Ok(());
            }
            let speculative = self.device_identity().is_some();
            let prepared = self
                .prepare_stream_state(&video_id, profile, max_quality, speculative)
                .await?;
            let mut prewarmed = self.prewarmed.lock().await;
            if let Some(pos) = prewarmed.iter().position(|(id, _)| id == &video_id) {
                prewarmed.remove(pos);
            }
            prewarmed.push_back((video_id, prepared));
            while prewarmed.len() > PREWARM_LIMIT {
                prewarmed.pop_front();
            }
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
            let mut slot = self.phone.lock().await;
            if let Some(previous) = slot.take() {
                previous.stop().await;
            }
            let session = PhoneInput::start(&lan_ipv4).await?;
            let dto = PhoneInputSessionDto {
                token: session.token.clone(),
                url: session.url.clone(),
            };
            *slot = Some(session);
            Ok(dto)
        })
    }

    fn poll_phone_input(&self, token: String) -> BoxFuture<'_, anyhow::Result<Option<String>>> {
        Box::pin(async move {
            let slot = self.phone.lock().await;
            let session = slot.as_ref().context("no phone input session")?;
            if session.token != token {
                bail!("phone input token does not match the active session");
            }
            Ok(session.poll())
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
            let mut path = format!(
                "/reading/bookapi/comment/list/v1/?comment_source=4&server_channel=18&group_type=30&comment_type=4&sort=1&count=20&aid=8662&book_id={}&group_id={}",
                urlencode(&series_id),
                urlencode(&episode_id)
            );
            if let Some(cursor) = cursor.as_deref() {
                path.push_str(&format!("&cursor={}", urlencode(cursor)));
            }

            let page = match self.get(&self.url(&path)).await {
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
            let path = format!(
                "/reading/bookapi/comment/list/v1/?comment_source=601&server_channel=1000&group_type=30&comment_type=20&sort=1&count=90&aid=8662&book_id={}&group_id={}&start_ms={}",
                urlencode(&series_id),
                urlencode(&episode_id),
                start_ms
            );
            let body = self.get(&self.url(&path)).await?;
            let window = timed_danmaku(&series_id, &episode_id, start_ms, duration_ms, &body, 1)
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
            let cookie = Self::cookie(&credentials_json)?;
            let body = self
                .cloud_get("/reading/user/info/v1/?aid=8662", &cookie)
                .await?;
            let profile = parse_profile(&body).map_err(engine_error_to_anyhow)?;
            if profile.biz_user_id.is_empty() {
                bail!("account profile has no biz_user_id — the session is not valid");
            }
            Ok(AccountProfileDto {
                user_id: profile.user_id,
                name: profile.name,
                avatar_url: String::new(),
            })
        })
    }

    fn cloud_favorites(
        &self,
        credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<SeriesCardDto>>> {
        Box::pin(async move {
            let cookie = Self::cookie(&credentials_json)?;
            let body = self
                .cloud_get(
                    "/reading/bookapi/bookshelf/video/info/v1/?aid=8662",
                    &cookie,
                )
                .await?;
            let items = parse_favorites(&body).map_err(engine_error_to_anyhow)?;
            Ok(items.into_iter().map(cloud_series_to_card).collect())
        })
    }

    fn cloud_history(
        &self,
        credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<CloudProgressDto>>> {
        Box::pin(async move {
            let cookie = Self::cookie(&credentials_json)?;
            let body = self
                .cloud_get("/reading/bookapi/read_progress/list/v1/?aid=8662", &cookie)
                .await?;
            let rows = parse_history(&body).map_err(engine_error_to_anyhow)?;
            Ok(rows
                .into_iter()
                .map(|row| CloudProgressDto {
                    series_id: row.book_id,
                    episode_id: row.item_id,
                    vid_index: 0,
                    current_play_ms: row.current_play_time,
                    total_ms: row.current_total_time,
                    progress_rate: if row.current_total_time == 0 {
                        0.0
                    } else {
                        row.current_play_time as f64 / row.current_total_time as f64
                    },
                    read_timestamp_ms: row.read_timestamp_ms as i64,
                })
                .collect())
        })
    }

    fn cloud_reservations(
        &self,
        credentials_json: String,
        online: bool,
    ) -> BoxFuture<'_, anyhow::Result<Vec<SeriesCardDto>>> {
        Box::pin(async move {
            let cookie = Self::cookie(&credentials_json)?;
            let body = self
                .cloud_get("/reading/user/subscribe/list/v0/?aid=8662", &cookie)
                .await?;
            let items = parse_reservations(&body, online).map_err(engine_error_to_anyhow)?;
            Ok(items.into_iter().map(cloud_series_to_card).collect())
        })
    }

    fn set_cloud_favorite(
        &self,
        credentials_json: String,
        series_id: String,
        add: bool,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let cookie = Self::cookie(&credentials_json)?;
            let payload = serde_json::json!({
                "item_id": series_id,
                "item_type": 3,
                "op_type": if add { 1 } else { 2 },
                "subscribe_source": 0,
            })
            .to_string();
            self.cloud_post(
                "/reading/bookapi/bookshelf/video/update/v1/?aid=8662",
                &cookie,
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
            let cookie = Self::cookie(&credentials_json)?;
            let payload = serde_json::json!({
                "item_id": series_id,
                "item_type": 3,
                "op_type": 1,
                "subscribe_source": 0,
            })
            .to_string();
            self.cloud_post(
                "/reading/bookapi/search/uncover_subscribe/v1/?aid=8662",
                &cookie,
                &payload,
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
            let cookie = Self::cookie(&credentials_json)?;
            // `vid_index` is one-based upstream (CloudAccount.kt:336-361).
            let payload = serde_json::json!({
                "book_id": progress.series_id,
                "item_id": progress.episode_id,
                "vid_index": progress.vid_index.max(1),
                "current_play_time": progress.current_play_ms,
                "current_total_time": progress.total_ms,
                "episode_count": episode_count,
                "read_timestamp_ms": progress.read_timestamp_ms,
                "book_type": 2,
                "progress_rate": progress.progress_rate,
                "player_cumulative_total_duration": progress.total_ms,
                "write_mode": 1,
            })
            .to_string();
            self.cloud_post(
                "/reading/bookapi/read_progress/upload/v1/?aid=8662",
                &cookie,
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
            self.slots.clear();
            self.streams.lock().await.clear();
            self.prewarmed.lock().await.clear();
            self.stream_models.lock().await.clear();
            self.close_stream_listener().await;
            Ok(registered.device_id)
        })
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
