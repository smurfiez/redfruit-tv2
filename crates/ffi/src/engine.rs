// SPDX-License-Identifier: GPL-3.0-only
//! The `EngineApi` seam, its placeholder engine and the global registry.
//!
//! `EngineApi` is object-safe (`Arc<dyn EngineApi>`), so widget tests can inject
//! a fake engine through [`set_engine_for_testing`] and never touch the network.

use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock, RwLock};

use crate::dto::*;

pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

macro_rules! engine_api_methods {
    ($($name:ident($($arg:ident: $ty:ty),* $(,)?) -> $ret:ty;)*) => {
        /// The engine surface consumed by the Flutter app.
        pub trait EngineApi: Send + Sync {
            $(fn $name(&self $(, $arg: $ty)*) -> BoxFuture<'_, anyhow::Result<$ret>>;)*
        }

        /// Placeholder engine used until a real (or fake) engine is registered.
        ///
        /// Every call fails with an explicit "engine not initialised" error
        /// rather than silently returning empty data.
        #[derive(Debug, Default)]
        pub struct UnavailableEngine {}

        impl EngineApi for UnavailableEngine {
            $(fn $name(&self $(, $arg: $ty)*) -> BoxFuture<'_, anyhow::Result<$ret>> {
                $(let _ = $arg;)*
                Box::pin(async move {
                    anyhow::bail!(concat!("engine not initialised: ", stringify!($name)))
                })
            })*
        }
    };
}

engine_api_methods! {
    init(cache_dir: String, stored_device_json: Option<String>) -> EngineInitDto;
    home_feed(page: i32, cursor: Option<String>) -> CatalogPageDto;
    discover_categories() -> Vec<CategoryTabDto>;
    discover_feed(category_id: String, topic_id: Option<String>, page: i32, cursor: Option<String>) -> CatalogPageDto;
    discover_filtered(
        selections: Vec<DiscoverFilterSelectionDto>,
        page: i32,
        cursor: Option<String>,
        force_refresh: bool,
    ) -> DiscoverFilteredPageDto;
    search(query: String, page: i32) -> CatalogPageDto;
    suggest(query: String) -> Vec<String>;
    ranking_boards(outer: String) -> RankSelectorDto;
    ranking(board: String, sub_board: Option<String>, page: i32) -> CatalogPageDto;
    series_detail(series_id: String) -> SeriesDetailDto;
    related_works(series_id: String) -> Vec<RelatedWorkDto>;
    producer_works(producer_id: String, producer_name: String, page: i32) -> CatalogPageDto;
    resolve_stream(video_id: String, supports_hevc: bool, max_height: u32, speculative: bool) -> StreamLadderDto;
    start_stream_proxy(video_id: String, max_quality: i32, supports_hevc: bool, max_height: u32) -> ActiveStreamDto;
    preload_stream_proxy(video_id: String, max_quality: i32, supports_hevc: bool, max_height: u32) -> ();
    preload_streams_proxy(video_ids: Vec<String>, max_quality: i32, supports_hevc: bool, max_height: u32) -> ();
    cancel_stream_preload() -> ();
    prewarm_stream_proxy(video_id: String, max_quality: i32, supports_hevc: bool, max_height: u32) -> ();
    stop_stream_proxy(token: String) -> ();
    image_proxy_url(raw_https_url: String) -> String;
    start_phone_input(lan_ipv4: String) -> PhoneInputSessionDto;
    poll_phone_input(token: String) -> Option<PhoneInputPollDto>;
    publish_phone_results(token: String, seq: u32, items: Vec<PhoneResultItemDto>, error: Option<String>) -> bool;
    stop_phone_input() -> ();
    comments(series_id: String, episode_id: String, cursor: Option<String>) -> CommentPageDto;
    timed_danmaku(series_id: String, episode_id: String, start_ms: u64, duration_ms: u64, cursor: Option<String>) -> DanmakuWindowDto;
    qr_begin() -> QrSessionDto;
    qr_poll(session_token: String) -> QrStatusDto;
    account_profile(credentials_json: String) -> AccountProfileDto;
    cloud_favorites(credentials_json: String) -> Vec<SeriesCardDto>;
    cloud_history(credentials_json: String) -> Vec<CloudProgressDto>;
    cloud_reservations(credentials_json: String, online: bool) -> Vec<SeriesCardDto>;
    set_cloud_favorite(credentials_json: String, series_id: String, add: bool) -> ();
    reserve_upcoming(credentials_json: String, series_id: String) -> ();
    upload_cloud_progress(credentials_json: String, progress: CloudProgressDto, episode_count: u32) -> ();
    reset_device_identity() -> String;
    diagnostics_snapshot() -> DiagnosticsDto;
    clear_image_cache() -> u64;
    clear_cover_cache() -> u64;
}

static ENGINE: OnceLock<RwLock<Arc<dyn EngineApi>>> = OnceLock::new();

fn slot() -> &'static RwLock<Arc<dyn EngineApi>> {
    ENGINE.get_or_init(|| RwLock::new(Arc::new(UnavailableEngine {})))
}

/// Register the engine every FFI call routes through (real engine in `init`,
/// fake engine in tests).
pub fn set_engine_for_testing(engine: Arc<dyn EngineApi>) {
    *slot().write().expect("engine lock poisoned") = engine;
    REGISTERED.store(true, Ordering::SeqCst);
}

static REGISTERED: AtomicBool = AtomicBool::new(false);
static ENGINE_INIT: OnceLock<()> = OnceLock::new();

/// Install the live [`crate::real_engine::RealEngine`] on first use.
///
/// An engine registered through [`set_engine_for_testing`] always wins, so
/// widget tests keep their fake. Construction is `OnceLock`-guarded: a second
/// caller waits for the first instead of observing the placeholder.
pub fn ensure_engine() {
    if REGISTERED.load(Ordering::SeqCst) {
        return;
    }
    ENGINE_INIT.get_or_init(|| {
        if REGISTERED.load(Ordering::SeqCst) {
            return;
        }
        match crate::real_engine::RealEngine::new_shared() {
            Ok(real) => {
                // `Arc<RealEngine>` coerces into the object-safe seam type; the
                // shared handle inside the engine is what the preload task owns.
                *slot().write().expect("engine lock poisoned") = real;
                REGISTERED.store(true, Ordering::SeqCst);
            }
            Err(error) => eprintln!("redfruit: falling back to the placeholder engine ({error})"),
        }
    });
}

/// The currently registered engine.
pub fn engine() -> Arc<dyn EngineApi> {
    slot().read().expect("engine lock poisoned").clone()
}
