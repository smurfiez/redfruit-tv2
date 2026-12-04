// SPDX-License-Identifier: GPL-3.0-only
//! Flutter-facing entry points — the only module FRB generates bindings for.
//!
//! There is exactly one typed function per [`EngineApi`](crate::engine::EngineApi)
//! method. FRB turns each of them into a typed Dart function and maps
//! `anyhow::Result` to a Dart future that throws, so no JSON envelope — and no
//! runtime-only method dispatch — crosses the boundary.
//!
//! Every function routes through the injectable seam ([`engine`]) so
//! [`set_engine_for_testing`](crate::engine::set_engine_for_testing) keeps
//! working: an offline test installs a fake engine and the typed surface
//! dispatches into it exactly like it dispatches into the live engine.

use crate::dto::*;
use crate::engine::{engine, ensure_engine};

/// Liveness probe used by the Dart seam and by codegen smoke checks.
pub fn ping() -> String {
    "pong".to_string()
}

// ---------------------------------------------------------------------------
// Bootstrap
// ---------------------------------------------------------------------------

/// Register the cache dir and (optionally) re-hydrate the stored device blob.
pub async fn init(
    cache_dir: String,
    stored_device_json: Option<String>,
) -> anyhow::Result<EngineInitDto> {
    ensure_engine();
    engine().init(cache_dir, stored_device_json).await
}

// ---------------------------------------------------------------------------
// Catalog
// ---------------------------------------------------------------------------

pub async fn home_feed(
    page: i32,
    cursor: Option<String>,
) -> anyhow::Result<CatalogPageDto> {
    ensure_engine();
    engine().home_feed(page, cursor).await
}

pub async fn discover_categories() -> anyhow::Result<Vec<CategoryTabDto>> {
    ensure_engine();
    engine().discover_categories().await
}

pub async fn discover_feed(
    category_id: String,
    topic_id: Option<String>,
    page: i32,
    cursor: Option<String>,
) -> anyhow::Result<CatalogPageDto> {
    ensure_engine();
    engine()
        .discover_feed(category_id, topic_id, page, cursor)
        .await
}

pub async fn discover_filtered(
    selections: Vec<DiscoverFilterSelectionDto>,
    page: i32,
    cursor: Option<String>,
    force_refresh: bool,
) -> anyhow::Result<DiscoverFilteredPageDto> {
    ensure_engine();
    engine()
        .discover_filtered(selections, page, cursor, force_refresh)
        .await
}

pub async fn search(query: String, page: i32) -> anyhow::Result<CatalogPageDto> {
    ensure_engine();
    engine().search(query, page).await
}

pub async fn suggest(query: String) -> anyhow::Result<Vec<String>> {
    ensure_engine();
    engine().suggest(query).await
}

pub async fn ranking_boards(outer: String) -> anyhow::Result<RankSelectorDto> {
    ensure_engine();
    engine().ranking_boards(outer).await
}

pub async fn ranking(
    board: String,
    sub_board: Option<String>,
    page: i32,
) -> anyhow::Result<CatalogPageDto> {
    ensure_engine();
    engine().ranking(board, sub_board, page).await
}

pub async fn series_detail(series_id: String) -> anyhow::Result<SeriesDetailDto> {
    ensure_engine();
    engine().series_detail(series_id).await
}

pub async fn related_works(series_id: String) -> anyhow::Result<Vec<RelatedWorkDto>> {
    ensure_engine();
    engine().related_works(series_id).await
}

pub async fn producer_works(
    producer_id: String,
    producer_name: String,
    page: i32,
) -> anyhow::Result<CatalogPageDto> {
    ensure_engine();
    engine()
        .producer_works(producer_id, producer_name, page)
        .await
}

// ---------------------------------------------------------------------------
// Playback
// ---------------------------------------------------------------------------

pub async fn resolve_stream(
    video_id: String,
    supports_hevc: bool,
    max_height: u32,
    speculative: bool,
) -> anyhow::Result<StreamLadderDto> {
    ensure_engine();
    engine()
        .resolve_stream(video_id, supports_hevc, max_height, speculative)
        .await
}

pub async fn start_stream_proxy(
    video_id: String,
    max_quality: i32,
    supports_hevc: bool,
    max_height: u32,
) -> anyhow::Result<ActiveStreamDto> {
    ensure_engine();
    engine()
        .start_stream_proxy(video_id, max_quality, supports_hevc, max_height)
        .await
}

pub async fn preload_stream_proxy(
    video_id: String,
    max_quality: i32,
    supports_hevc: bool,
    max_height: u32,
) -> anyhow::Result<()> {
    ensure_engine();
    engine()
        .preload_stream_proxy(video_id, max_quality, supports_hevc, max_height)
        .await
}

/// Batch-prewarm a wave of episodes into the on-disk cache with ONE model
/// request: ids already complete on disk are skipped, the rest resolve through
/// one batch-preload POST and download through the same path the single
/// preload uses. Runs at most one concurrent batch; `cancelStreamPreload`
/// stops it.
pub async fn preload_streams_proxy(
    video_ids: Vec<String>,
    max_quality: i32,
    supports_hevc: bool,
    max_height: u32,
) -> anyhow::Result<()> {
    ensure_engine();
    engine()
        .preload_streams_proxy(video_ids, max_quality, supports_hevc, max_height)
        .await
}

/// Abort the running background preload (if any). Safe to call any time.
pub async fn cancel_stream_preload() -> anyhow::Result<()> {
    ensure_engine();
    engine().cancel_stream_preload().await
}

pub async fn prewarm_stream_proxy(
    video_id: String,
    max_quality: i32,
    supports_hevc: bool,
    max_height: u32,
) -> anyhow::Result<()> {
    ensure_engine();
    engine()
        .prewarm_stream_proxy(video_id, max_quality, supports_hevc, max_height)
        .await
}

pub async fn stop_stream_proxy(token: String) -> anyhow::Result<()> {
    ensure_engine();
    engine().stop_stream_proxy(token).await
}

pub async fn image_proxy_url(raw_https_url: String) -> anyhow::Result<String> {
    ensure_engine();
    engine().image_proxy_url(raw_https_url).await
}

// ---------------------------------------------------------------------------
// Phone input
// ---------------------------------------------------------------------------

pub async fn start_phone_input(lan_ipv4: String) -> anyhow::Result<PhoneInputSessionDto> {
    ensure_engine();
    engine().start_phone_input(lan_ipv4).await
}

pub async fn poll_phone_input(token: String) -> anyhow::Result<Option<PhoneInputPollDto>> {
    ensure_engine();
    engine().poll_phone_input(token).await
}

pub async fn publish_phone_results(
    token: String,
    seq: u32,
    items: Vec<PhoneResultItemDto>,
    error: Option<String>,
) -> anyhow::Result<bool> {
    ensure_engine();
    engine().publish_phone_results(token, seq, items, error).await
}

pub async fn stop_phone_input() -> anyhow::Result<()> {
    ensure_engine();
    engine().stop_phone_input().await
}

// ---------------------------------------------------------------------------
// Social
// ---------------------------------------------------------------------------

pub async fn comments(
    series_id: String,
    episode_id: String,
    cursor: Option<String>,
) -> anyhow::Result<CommentPageDto> {
    ensure_engine();
    engine().comments(series_id, episode_id, cursor).await
}

pub async fn timed_danmaku(
    series_id: String,
    episode_id: String,
    start_ms: u64,
    duration_ms: u64,
    cursor: Option<String>,
) -> anyhow::Result<DanmakuWindowDto> {
    ensure_engine();
    engine()
        .timed_danmaku(series_id, episode_id, start_ms, duration_ms, cursor)
        .await
}

// ---------------------------------------------------------------------------
// Account
// ---------------------------------------------------------------------------

pub async fn qr_begin() -> anyhow::Result<QrSessionDto> {
    ensure_engine();
    engine().qr_begin().await
}

pub async fn qr_poll(session_token: String) -> anyhow::Result<QrStatusDto> {
    ensure_engine();
    engine().qr_poll(session_token).await
}

pub async fn account_profile(credentials_json: String) -> anyhow::Result<AccountProfileDto> {
    ensure_engine();
    engine().account_profile(credentials_json).await
}

pub async fn cloud_favorites(credentials_json: String) -> anyhow::Result<Vec<SeriesCardDto>> {
    ensure_engine();
    engine().cloud_favorites(credentials_json).await
}

pub async fn cloud_history(credentials_json: String) -> anyhow::Result<Vec<CloudProgressDto>> {
    ensure_engine();
    engine().cloud_history(credentials_json).await
}

pub async fn cloud_reservations(
    credentials_json: String,
    online: bool,
) -> anyhow::Result<Vec<SeriesCardDto>> {
    ensure_engine();
    engine().cloud_reservations(credentials_json, online).await
}

pub async fn set_cloud_favorite(
    credentials_json: String,
    series_id: String,
    add: bool,
) -> anyhow::Result<()> {
    ensure_engine();
    engine()
        .set_cloud_favorite(credentials_json, series_id, add)
        .await
}

pub async fn reserve_upcoming(
    credentials_json: String,
    series_id: String,
) -> anyhow::Result<()> {
    ensure_engine();
    engine()
        .reserve_upcoming(credentials_json, series_id)
        .await
}

pub async fn upload_cloud_progress(
    credentials_json: String,
    progress: CloudProgressDto,
    episode_count: u32,
) -> anyhow::Result<()> {
    ensure_engine();
    engine()
        .upload_cloud_progress(credentials_json, progress, episode_count)
        .await
}

pub async fn reset_device_identity() -> anyhow::Result<String> {
    ensure_engine();
    engine().reset_device_identity().await
}

// ---------------------------------------------------------------------------
// Diagnostics
// ---------------------------------------------------------------------------

pub async fn diagnostics_snapshot() -> anyhow::Result<DiagnosticsDto> {
    ensure_engine();
    engine().diagnostics_snapshot().await
}

pub async fn clear_image_cache() -> anyhow::Result<u64> {
    ensure_engine();
    engine().clear_image_cache().await
}

pub async fn clear_cover_cache() -> anyhow::Result<u64> {
    ensure_engine();
    engine().clear_cover_cache().await
}
