// SPDX-License-Identifier: GPL-3.0-only
//! Offline FFI surface tests: the seam is object-safe, dispatchable and redacts.

use std::sync::Arc;

use redfruit_ffi::api::call;
use redfruit_ffi::engine::{set_engine_for_testing, BoxFuture, EngineApi};
use redfruit_ffi::dto::*;

/// Minimal fake engine: answers only what this test asks for.
#[derive(Debug, Default)]
struct FakeEngine {
    home_calls: std::sync::atomic::AtomicUsize,
}

macro_rules! unimplemented_methods {
    ($($name:ident($($arg:ident: $ty:ty),* $(,)?) -> $ret:ty;)*) => {
        $(fn $name(&self $(, $arg: $ty)*) -> BoxFuture<'_, anyhow::Result<$ret>> {
            $(let _ = $arg;)*
            Box::pin(async move { anyhow::bail!(concat!("not used by this test: ", stringify!($name))) })
        })*
    };
}

impl EngineApi for FakeEngine {
    fn init(&self, cache_dir: String, _stored: Option<String>) -> BoxFuture<'_, anyhow::Result<EngineInitDto>> {
        Box::pin(async move {
            Ok(EngineInitDto {
                device_id: "333".into(),
                install_id: "444".into(),
                cache_dir,
            })
        })
    }

    fn home_feed(&self, page: i32, _cursor: Option<String>) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        self.home_calls
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        Box::pin(async move {
            Ok(CatalogPageDto {
                items: vec![SeriesCardDto {
                    id: "1004".into(),
                    title: "Fake Drama".into(),
                    ..Default::default()
                }],
                page,
                next_cursor: None,
                has_more: false,
            })
        })
    }

    fn qr_poll(&self, _session_token: String) -> BoxFuture<'_, anyhow::Result<QrStatusDto>> {
        Box::pin(async move {
            Ok(QrStatusDto {
                state: "authorized".into(),
                credentials_json: Some("super-secret-cookie".into()),
            })
        })
    }
    unimplemented_methods! {
        discover_categories() -> Vec<CategoryTabDto>;
        discover_feed(category_id: String, topic_id: Option<String>, page: i32, cursor: Option<String>) -> CatalogPageDto;
        search(query: String, page: i32) -> CatalogPageDto;
        suggest(query: String) -> Vec<String>;
        ranking(board: String, page: i32) -> CatalogPageDto;
        series_detail(series_id: String) -> SeriesDetailDto;
        related_works(series_id: String) -> Vec<RelatedWorkDto>;
        producer_works(producer_id: String, producer_name: String, page: i32) -> CatalogPageDto;
        resolve_stream(video_id: String, supports_hevc: bool, max_height: u32, speculative: bool) -> StreamLadderDto;
        start_stream_proxy(video_id: String, max_quality: i32, supports_hevc: bool, max_height: u32) -> ActiveStreamDto;
        prewarm_stream_proxy(video_id: String, max_quality: i32, supports_hevc: bool, max_height: u32) -> ();
        stop_stream_proxy(token: String) -> ();
        image_proxy_url(raw_https_url: String) -> String;
        start_phone_input(lan_ipv4: String) -> PhoneInputSessionDto;
        poll_phone_input(token: String) -> Option<String>;
        stop_phone_input() -> ();
        comments(series_id: String, episode_id: String, cursor: Option<String>) -> CommentPageDto;
        timed_danmaku(series_id: String, episode_id: String, start_ms: u64, duration_ms: u64, cursor: Option<String>) -> DanmakuWindowDto;
        qr_begin() -> QrSessionDto;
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
    }
}


fn install_fake() -> Arc<FakeEngine> {
    let fake = Arc::new(FakeEngine::default());
    set_engine_for_testing(fake.clone());
    fake
}

#[tokio::test]
async fn engine_seam_dispatches_home_feed_json() {
    install_fake();
    let body = call("home_feed".into(), r#"{"page":2}"#.into())
        .await
        .expect("home_feed dispatch");
    let page: CatalogPageDto = serde_json::from_str(&body).expect("decode CatalogPageDto");
    assert_eq!(page.page, 2);
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].title, "Fake Drama");
}

#[tokio::test]
async fn qr_poll_credentials_never_appear_in_debug() {
    install_fake();
    let status = QrStatusDto {
        state: "authorized".into(),
        credentials_json: Some("super-secret-cookie".into()),
    };
    let rendered = format!("{status:?}");
    assert!(rendered.contains("[redacted]"));
    assert!(!rendered.contains("super-secret-cookie"));
}

#[tokio::test]
async fn unknown_method_is_a_clean_error() {
    install_fake();
    let error = call("teleport".into(), "{}".into())
        .await
        .expect_err("unknown method must fail");
    assert!(error.contains("unsupported engine method"));
}

#[tokio::test]
async fn ping_round_trips() {
    assert_eq!(redfruit_ffi::ping(), "pong");
}
