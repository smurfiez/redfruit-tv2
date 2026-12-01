// SPDX-License-Identifier: GPL-3.0-only
//! `EngineApi` implementation backed by `redfruit_engine`.
//!
//! Only operations the engine can serve end-to-end today are wired: catalog
//! fetch+parse, detail, related, producer, stream resolution, QR login and
//! diagnostics. Everything else fails with an explicit "not wired" error rather
//! than returning fabricated or empty data.

use std::collections::BTreeMap;
use std::sync::{Arc, RwLock};

use anyhow::{bail, Context};
use redfruit_engine::catalog::home::{categories_from, discover_page};
use redfruit_engine::catalog::ranking::ranking_page;
use redfruit_engine::catalog::suggest::suggest_from;
use redfruit_engine::catalog::{detail_merge, home_feed, search_feed};
use redfruit_engine::social::comments::{app_comments, timed_danmaku};
use redfruit_engine::crypto::media_crypto::{prepare, Prepared};
use redfruit_engine::error::EngineError;
use redfruit_engine::http::{build_http_client, HttpClient};
use redfruit_engine::identity::device::{parse as parse_registered, Registered};
use redfruit_engine::local_srv::StreamState;
use redfruit_engine::playback::{candidates_for, endpoint, model, pick, StreamInfo};
use redfruit_engine::scope::RequestScope;
use redfruit_engine::social::account::{
    favorites as parse_favorites, history as parse_history, profile as parse_profile,
    qr_begin_at, qr_poll_at, reservations as parse_reservations, QrStatus,
};

use crate::local::{stream_server, ImageProxy, PhoneInput, Server};

use crate::dto::*;
use crate::engine::{BoxFuture, EngineApi};

const REQUEST_TIMEOUT_MS: u64 = 8_000;

/// Refuse to buffer a source larger than this in memory for the stream proxy.
const MAX_STREAM_BYTES: u64 = 512 * 1024 * 1024;

/// One decrypted playback served from loopback.
struct ActiveStream {
    token: String,
    url: String,
    quality: String,
    server: Server,
}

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
    streams: tokio::sync::Mutex<BTreeMap<String, ActiveStream>>,
    prewarmed: tokio::sync::Mutex<BTreeMap<String, ActiveStream>>,
    phone: tokio::sync::Mutex<Option<PhoneInput>>,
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
            .unwrap_or_else(|_| format!("https://{}", endpoint::PRIMARY_MODEL_HOST));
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
            streams: tokio::sync::Mutex::new(BTreeMap::new()),
            prewarmed: tokio::sync::Mutex::new(BTreeMap::new()),
            phone: tokio::sync::Mutex::new(None),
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

    async fn get(&self, url: &str) -> anyhow::Result<String> {
        let scope = RequestScope::foreground();
        let body = scope
            .sign_and_fetch(&self.client, url, None)
            .await
            .map_err(engine_error_to_anyhow)?;
        if body.trim().is_empty() {
            bail!("upstream returned an empty body for {url}");
        }
        Ok(body)
    }

    async fn post(&self, url: &str, payload: &str) -> anyhow::Result<String> {
        let scope = RequestScope::foreground();
        let body = scope
            .sign_and_fetch(&self.client, url, Some(payload))
            .await
            .map_err(engine_error_to_anyhow)?;
        if body.trim().is_empty() {
            bail!("upstream returned an empty body for {url}");
        }
        Ok(body)
    }

    fn device_snapshot(&self) -> BTreeMap<String, String> {
        self.device.read().expect("device lock").clone()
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

    /// Resolve a video id to its rendition rows and the pick for this player.
    async fn ladder(
        &self,
        video_id: &str,
        supports_hevc: bool,
        max_height: u32,
    ) -> anyhow::Result<(Vec<StreamInfo>, StreamInfo)> {
        let values = endpoint::query_current_app(&self.device_snapshot());
        let url = endpoint::ladder_url(Some(&self.model_base()), &values);
        // Built with serde so a hostile id can never break the JSON body.
        let payload = serde_json::json!({ "video_id": video_id }).to_string();
        let body = self.post(&url, &payload).await?;
        let value: serde_json::Value =
            serde_json::from_str(&body).context("ladder response is not JSON")?;
        let video_model = model(&value, video_id).context("no video model in response")?;
        let rows = candidates_for(&video_model, supports_hevc);
        let selected = pick(&rows, max_height as i32).map_err(engine_error_to_anyhow)?;
        Ok((rows, selected))
    }

    /// Download the encrypted source for a rendition, refusing absurd sizes.
    async fn download_source(&self, url: &str) -> anyhow::Result<Vec<u8>> {
        let response = self
            .client
            .get(url)
            .send()
            .await
            .with_context(|| format!("cannot fetch source {url}"))?;
        if !response.status().is_success() {
            bail!("source fetch failed with HTTP {}", response.status());
        }
        if let Some(length) = response.content_length() {
            if length > MAX_STREAM_BYTES {
                bail!("source is {length} bytes, above the {MAX_STREAM_BYTES} byte cap");
            }
        }
        let bytes = response.bytes().await.context("truncated source body")?;
        if bytes.len() as u64 > MAX_STREAM_BYTES {
            bail!("source is {} bytes, above the cap", bytes.len());
        }
        Ok(bytes.to_vec())
    }

    async fn build_stream(
        &self,
        video_id: &str,
        supports_hevc: bool,
        max_height: u32,
    ) -> anyhow::Result<ActiveStream> {
        let (_, selected) = self.ladder(video_id, supports_hevc, max_height).await?;
        let source = self.download_source(&selected.url).await?;
        let prepared: Prepared = prepare(&source, selected.key.as_ref())
            .map_err(engine_error_to_anyhow)?;
        let state = StreamState {
            prepared: Arc::new(prepared),
            key: selected.key.map(Arc::new),
            full: Arc::new(source),
        };
        let server = Server::start(stream_server(state), "127.0.0.1:0").await?;
        let token = random_token();
        Ok(ActiveStream {
            url: server.url("/stream"),
            quality: selected.quality,
            token,
            server,
        })
    }

    /// Category/topic landpage path, shared by `discover_categories` and
    /// `discover_feed`.
    const LANDPAGE: &'static str = "/reading/distribution/category/landpage/v/";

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

    async fn cloud_post(
        &self,
        path: &str,
        cookie: &str,
        payload: &str,
    ) -> anyhow::Result<String> {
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
            let mut path = if cursor.is_some() || page > 1 {
                format!("/reading/bookapi/bookmall/cell/change/v1/?page={page}")
            } else {
                "/reading/bookapi/bookmall/tab/v1/".to_string()
            };
            if let Some(cursor) = cursor.as_deref() {
                path.push_str(&format!("&cursor={}", urlencode(cursor)));
            }
            let body = self.get(&self.url(&path)).await?;
            home_feed(&body)
                .map(to_page)
                .map_err(engine_error_to_anyhow)
        })
    }

    fn search(&self, query: String, page: i32) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move {
            let path = format!(
                "/reading/bookapi/search/page/v1/?query={}&page={}&aid=8662",
                urlencode(&query),
                page
            );
            let body = self.get(&self.url(&path)).await?;
            search_feed(&body)
                .map(to_page)
                .map_err(engine_error_to_anyhow)
        })
    }

    fn series_detail(&self, series_id: String) -> BoxFuture<'_, anyhow::Result<SeriesDetailDto>> {
        Box::pin(async move {
            let path = format!(
                "/reading/bookapi/multi-detail/v1/?book_id={}&aid=8662",
                series_id
            );
            let body = self.get(&self.url(&path)).await?;
            detail_merge(&body)
                .map(to_detail)
                .map_err(engine_error_to_anyhow)
        })
    }

    fn related_works(
        &self,
        series_id: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<RelatedWorkDto>>> {
        Box::pin(async move {
            let path = format!(
                "/reading/bookapi/related/v1/?book_id={}&aid=8662",
                series_id
            );
            let body = self.get(&self.url(&path)).await?;
            let works =
                redfruit_engine::catalog::related_works(&body).map_err(engine_error_to_anyhow)?;
            let ordered = redfruit_engine::catalog::order_by_season(works);
            Ok(ordered
                .into_iter()
                .map(|w| RelatedWorkDto {
                    series: SeriesCardDto {
                        id: w.id,
                        title: w.title,
                        cover_url: w.cover_url,
                        ..Default::default()
                    },
                    season_number: Some(w.season),
                    upcoming: false,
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
            let path = format!(
                "/reading/bookapi/producer/works/v1/?producer_id={}&page={}&aid=8662",
                producer_id, page
            );
            let body = self.get(&self.url(&path)).await?;
            let works = redfruit_engine::catalog::producer_works(&body)
                .map_err(engine_error_to_anyhow)
                .with_context(|| format!("producer {producer_name}"))?;
            Ok(CatalogPageDto {
                items: works.works.into_iter().map(to_card).collect(),
                page,
                next_cursor: None,
                has_more: false,
            })
        })
    }

    fn resolve_stream(
        &self,
        video_id: String,
        supports_hevc: bool,
        max_height: u32,
        _speculative: bool,
    ) -> BoxFuture<'_, anyhow::Result<StreamLadderDto>> {
        Box::pin(async move {
            let (rows, selected) = self.ladder(&video_id, supports_hevc, max_height).await?;
            let renditions: Vec<StreamRenditionDto> = rows
                .iter()
                .map(|r| StreamRenditionDto {
                    url: r.url.clone(),
                    quality: r.quality.clone(),
                    key: r.key.map(hex::encode).unwrap_or_default(),
                    backup_url: r.backup_url.clone(),
                })
                .collect();
            let selected_index = renditions
                .iter()
                .position(|r| r.url == selected.url)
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
            let path = format!("{}?aid=8662", Self::LANDPAGE);
            let body = self.get(&self.url(&path)).await?;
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
            let mut path = format!(
                "{}?aid=8662&category_id={}&page={}",
                Self::LANDPAGE,
                urlencode(&category_id),
                page
            );
            if let Some(topic_id) = topic_id.as_deref() {
                path.push_str(&format!("&topic_id={}", urlencode(topic_id)));
            }
            if let Some(cursor) = cursor.as_deref() {
                path.push_str(&format!("&cursor={}", urlencode(cursor)));
            }
            let body = self.get(&self.url(&path)).await?;
            discover_page(&body, page)
                .map(to_page)
                .map_err(engine_error_to_anyhow)
        })
    }

    fn suggest(&self, query: String) -> BoxFuture<'_, anyhow::Result<Vec<String>>> {
        Box::pin(async move {
            if query.trim().is_empty() {
                return Ok(Vec::new());
            }
            let path = format!(
                "/reading/bookapi/search/suggest/v1/?query={}&aid=8662",
                urlencode(&query)
            );
            let body = self.get(&self.url(&path)).await?;
            suggest_from(&body).map_err(engine_error_to_anyhow)
        })
    }

    fn ranking(&self, board: String, page: i32) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move {
            let path = format!(
                "/reading/bookapi/rank/list/v1/?board={}&page={}&aid=8662",
                urlencode(&board),
                page
            );
            let body = self.get(&self.url(&path)).await?;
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
            // A prewarmed stream is already decrypted; hand it over instead of
            // downloading the same episode twice.
            let reuse = self.prewarmed.lock().await.remove(&video_id);
            let stream = match reuse {
                Some(stream) => stream,
                None => self.build_stream(&video_id, supports_hevc, height).await?,
            };
            let dto = ActiveStreamDto {
                token: stream.token.clone(),
                local_url: stream.url.clone(),
                quality: stream.quality.clone(),
            };
            self.streams.lock().await.insert(stream.token.clone(), stream);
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
            if self.prewarmed.lock().await.contains_key(&video_id) {
                return Ok(());
            }
            let height = requested_height(max_quality, max_height);
            let stream = self.build_stream(&video_id, supports_hevc, height).await?;
            self.prewarmed.lock().await.insert(video_id, stream);
            Ok(())
        })
    }

    fn stop_stream_proxy(&self, token: String) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let stream = self.streams.lock().await.remove(&token);
            match stream {
                Some(stream) => {
                    stream.server.stop().await;
                    Ok(())
                }
                None => bail!("no active stream for token"),
            }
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
                Ok(body) => app_comments(&series_id, &episode_id, &body, 1)
                    .map_err(engine_error_to_anyhow),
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
                .cloud_get("/reading/bookapi/bookshelf/video/info/v1/?aid=8662", &cookie)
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
            // Any stream proxied under the old identity is no longer usable.
            for (_, stream) in std::mem::take(&mut *self.streams.lock().await) {
                stream.server.stop().await;
            }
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
    let quality = if max_quality > 0 { max_quality as u32 } else { u32::MAX };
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

fn random_bytes() -> [u8; 32] {
    use rand::RngCore;
    let mut bytes = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut bytes);
    bytes
}

fn random_token() -> String {
    use rand::RngCore;
    let mut bytes = [0u8; 8];
    rand::thread_rng().fill_bytes(&mut bytes);
    hex::encode(bytes)
}
