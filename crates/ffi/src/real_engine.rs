// SPDX-License-Identifier: GPL-3.0-only
//! `EngineApi` implementation backed by `redfruit_engine`.
//!
//! Only operations the engine can serve end-to-end today are wired: catalog
//! fetch+parse, detail, related, producer, stream resolution, QR login and
//! diagnostics. Everything else fails with an explicit "not wired" error rather
//! than returning fabricated or empty data.

use std::collections::BTreeMap;
use std::sync::RwLock;

use anyhow::{bail, Context};
use redfruit_engine::catalog::{detail_merge, home_feed, search_feed};
use redfruit_engine::error::EngineError;
use redfruit_engine::http::{build_http_client, HttpClient};
use redfruit_engine::identity::device::{parse as parse_registered, Registered};
use redfruit_engine::playback::{candidates_for, endpoint, model, pick};
use redfruit_engine::scope::RequestScope;
use redfruit_engine::social::account::{qr_begin, qr_poll, QrStatus};

use crate::dto::*;
use crate::engine::{BoxFuture, EngineApi};

const REQUEST_TIMEOUT_MS: u64 = 8_000;

/// The live engine: one HTTP client, one upstream base and the cached device id.
pub struct RealEngine {
    client: HttpClient,
    base: String,
    model_host: String,
    cache_dir: RwLock<String>,
    device: RwLock<BTreeMap<String, String>>,
}

impl std::fmt::Debug for RealEngine {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RealEngine")
            .field("base", &self.base)
            .field("model_host", &self.model_host)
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
        Ok(Self {
            client,
            base,
            model_host,
            cache_dir: RwLock::new(String::new()),
            device: RwLock::new(redfruit_engine::identity::device::default_device()),
        })
    }

    fn url(&self, path: &str) -> String {
        format!("{}{}", self.base.trim_end_matches('/'), path)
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

fn unwired(method: &str) -> anyhow::Error {
    anyhow::anyhow!("{method} is not wired to a live transport yet")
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
            let values = endpoint::query_current_app(&self.device_snapshot());
            let url = endpoint::ladder_url(Some(&self.model_host), &values);
            // Built with serde so a hostile id can never break the JSON body.
            let payload = serde_json::json!({ "video_id": video_id }).to_string();
            let body = self.post(&url, &payload).await?;
            let value: serde_json::Value =
                serde_json::from_str(&body).context("ladder response is not JSON")?;
            let video_model = model(&value, &video_id).context("no video model in response")?;
            let rows = candidates_for(&video_model, supports_hevc);
            let selected = pick(&rows, max_height as i32).map_err(engine_error_to_anyhow)?;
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
            let session = qr_begin().map_err(engine_error_to_anyhow)?;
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
            let status = qr_poll(&session_token, 0).map_err(engine_error_to_anyhow)?;
            Ok(qr_state(status))
        })
    }

    fn diagnostics_snapshot(&self) -> BoxFuture<'_, anyhow::Result<DiagnosticsDto>> {
        Box::pin(async move {
            Ok(DiagnosticsDto {
                device_id: self.device_id(),
                app_version: env!("CARGO_PKG_VERSION").to_string(),
                cache_bytes: 0,
                active_streams: 0,
            })
        })
    }

    fn clear_image_cache(&self) -> BoxFuture<'_, anyhow::Result<u64>> {
        // Nothing is cached on disk yet, so the honest answer is "0 bytes freed".
        Box::pin(async move { Ok(0) })
    }

    fn discover_categories(&self) -> BoxFuture<'_, anyhow::Result<Vec<CategoryTabDto>>> {
        Box::pin(async move { Err(unwired("discover_categories")) })
    }

    fn discover_feed(
        &self,
        _category_id: String,
        _topic_id: Option<String>,
        _page: i32,
        _cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move { Err(unwired("discover_feed")) })
    }

    fn suggest(&self, _query: String) -> BoxFuture<'_, anyhow::Result<Vec<String>>> {
        Box::pin(async move { Err(unwired("suggest")) })
    }

    fn ranking(&self, _board: String, _page: i32) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        Box::pin(async move { Err(unwired("ranking")) })
    }

    fn start_stream_proxy(
        &self,
        _video_id: String,
        _max_quality: i32,
        _supports_hevc: bool,
        _max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<ActiveStreamDto>> {
        Box::pin(async move { Err(unwired("start_stream_proxy")) })
    }

    fn prewarm_stream_proxy(
        &self,
        _video_id: String,
        _max_quality: i32,
        _supports_hevc: bool,
        _max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move { Err(unwired("prewarm_stream_proxy")) })
    }

    fn stop_stream_proxy(&self, _token: String) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move { Err(unwired("stop_stream_proxy")) })
    }

    fn image_proxy_url(&self, _raw_https_url: String) -> BoxFuture<'_, anyhow::Result<String>> {
        Box::pin(async move { Err(unwired("image_proxy_url")) })
    }

    fn start_phone_input(
        &self,
        _lan_ipv4: String,
    ) -> BoxFuture<'_, anyhow::Result<PhoneInputSessionDto>> {
        Box::pin(async move { Err(unwired("start_phone_input")) })
    }

    fn poll_phone_input(&self, _token: String) -> BoxFuture<'_, anyhow::Result<Option<String>>> {
        Box::pin(async move { Err(unwired("poll_phone_input")) })
    }

    fn stop_phone_input(&self) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move { Err(unwired("stop_phone_input")) })
    }

    fn comments(
        &self,
        _series_id: String,
        _episode_id: String,
        _cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CommentPageDto>> {
        Box::pin(async move { Err(unwired("comments")) })
    }

    fn timed_danmaku(
        &self,
        _series_id: String,
        _episode_id: String,
        _start_ms: u64,
        _duration_ms: u64,
        _cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<DanmakuWindowDto>> {
        Box::pin(async move { Err(unwired("timed_danmaku")) })
    }

    fn account_profile(
        &self,
        _credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<AccountProfileDto>> {
        Box::pin(async move { Err(unwired("account_profile")) })
    }

    fn cloud_favorites(
        &self,
        _credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<SeriesCardDto>>> {
        Box::pin(async move { Err(unwired("cloud_favorites")) })
    }

    fn cloud_history(
        &self,
        _credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<CloudProgressDto>>> {
        Box::pin(async move { Err(unwired("cloud_history")) })
    }

    fn cloud_reservations(
        &self,
        _credentials_json: String,
        _online: bool,
    ) -> BoxFuture<'_, anyhow::Result<Vec<SeriesCardDto>>> {
        Box::pin(async move { Err(unwired("cloud_reservations")) })
    }

    fn set_cloud_favorite(
        &self,
        _credentials_json: String,
        _series_id: String,
        _add: bool,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move { Err(unwired("set_cloud_favorite")) })
    }

    fn reserve_upcoming(
        &self,
        _credentials_json: String,
        _series_id: String,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move { Err(unwired("reserve_upcoming")) })
    }

    fn upload_cloud_progress(
        &self,
        _credentials_json: String,
        _progress: CloudProgressDto,
        _episode_count: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move { Err(unwired("upload_cloud_progress")) })
    }

    fn reset_device_identity(&self) -> BoxFuture<'_, anyhow::Result<String>> {
        Box::pin(async move { Err(unwired("reset_device_identity")) })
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
