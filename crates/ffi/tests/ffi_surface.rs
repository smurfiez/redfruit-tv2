// SPDX-License-Identifier: GPL-3.0-only
//! Offline FFI surface tests: the seam is object-safe, dispatchable and redacts.

use std::sync::Arc;

use redfruit_ffi::api::call;
use redfruit_ffi::dto::*;
use redfruit_ffi::engine::{set_engine_for_testing, BoxFuture, EngineApi};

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
    fn init(
        &self,
        cache_dir: String,
        _stored: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<EngineInitDto>> {
        Box::pin(async move {
            Ok(EngineInitDto {
                device_id: "333".into(),
                install_id: "444".into(),
                cache_dir,
            })
        })
    }

    fn home_feed(
        &self,
        page: i32,
        _cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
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

static SEAM: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Tests share one process-global engine slot and environment, so they must not
/// run concurrently with each other. The lock is async so it can be held across
/// the awaited bridge calls without blocking the test runtime.
async fn seam() -> tokio::sync::MutexGuard<'static, ()> {
    SEAM.lock().await
}

fn install_fake() -> Arc<FakeEngine> {
    let fake = Arc::new(FakeEngine::default());
    set_engine_for_testing(fake.clone());
    fake
}

#[tokio::test]
async fn engine_seam_dispatches_home_feed_json() {
    let _guard = seam().await;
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
    let _guard = seam().await;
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
    let _guard = seam().await;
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

// ---------------------------------------------------------------------------
// RealEngine: the live adapter, exercised against a local mock upstream.
// ---------------------------------------------------------------------------

use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

#[tokio::test]
async fn real_engine_fetches_and_parses_catalog_and_detail() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookmall/tab/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"items":[{"id":"1004","title":"Live Drama","cover_url":"https://cdn.test/c.jpg"}]}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/multi-detail/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"id":"1004","title":"Live Drama","total_episodes":1,"episodes":[{"id":"e1","number":1,"title":"One"}]}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");
    let feed = engine.home_feed(1, None).await.expect("home feed");
    assert_eq!(feed.items.len(), 1);
    assert_eq!(feed.items[0].title, "Live Drama");

    let detail = engine.series_detail("1004".into()).await.expect("detail");
    assert_eq!(detail.title, "Live Drama");
    assert_eq!(detail.episodes.len(), 1);
}

#[tokio::test]
async fn real_engine_reports_unwired_operations_explicitly() {
    let _guard = seam().await;
    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");
    let error = engine
        .cloud_favorites("{}".into())
        .await
        .expect_err("a credentials blob without a cookie cannot reach the account API");
    assert!(error.to_string().contains("no cookie"), "got: {error}");

}

/// The discover/suggest/ranking/comment surfaces parse real upstream shapes.
#[tokio::test]
async fn real_engine_parses_discover_suggest_ranking_and_comments() {
    use wiremock::matchers::{method, path, query_param};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let _guard = seam().await;
    let server = MockServer::start().await;

    Mock::given(method("GET"))
        .and(path("/reading/distribution/category/landpage/v/"))
        .and(query_param("category_id", "7"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": {
                "items": [{"id": "s9", "title": "Category Pick", "episode_count": 3}],
                "has_more": true
            }
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/distribution/category/landpage/v/"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": {"categories": [{
                "id": "7", "name": "Drama",
                "topics": [{"id": "t1", "name": "Romance"}]
            }]}
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/search/suggest/v1/"))
        .and(query_param("query", "dr"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": {"suggest_words": ["drama", "dragon", "drama"]}
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/rank/list/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": {"list": [{"id": "s2", "title": "Ranked One"}]}
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/comment/list/v1/"))
        .and(query_param("comment_source", "601"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "common": {"group_id": "e1"},
            "extra": {"next_query_danmaku_list_time": 9000},
            "danmaku": [{"id": "d1", "time_ms": 1200, "content": "lol", "color": "#00ff00"}]
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/comment/list/v1/"))
        .and(query_param("comment_source", "4"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "common": {"group_id": "e1"},
            "expand": {"book_id": "s1"},
            "cursor": "next",
            "comments": [{"id": "c1", "user_name": "Fan", "content": "great", "likes": 3}]
        })))
        .mount(&server)
        .await;

    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");

    let tabs = engine.discover_categories().await.expect("categories");
    assert_eq!(1, tabs.len());
    assert_eq!("Drama", tabs[0].label);
    assert_eq!("Romance", tabs[0].topics[0].label);

    let page = engine
        .discover_feed("7".into(), None, 1, None)
        .await
        .expect("discover feed");
    assert_eq!("Category Pick", page.items[0].title);
    assert!(page.has_more);

    let terms = engine.suggest("dr".into()).await.expect("suggest");
    assert_eq!(vec!["drama".to_string(), "dragon".to_string()], terms);

    let ranked = engine.ranking("hot_drama".into(), 1).await.expect("ranking");
    assert_eq!("Ranked One", ranked.items[0].title);

    let comments = engine
        .comments("s1".into(), "e1".into(), None)
        .await
        .expect("comments");
    assert_eq!(1, comments.comments.len());
    assert_eq!("Fan", comments.comments[0].user_name);
    assert_eq!(3, comments.comments[0].likes);
    assert!(!comments.at_end);

    let danmaku = engine
        .timed_danmaku("s1".into(), "e1".into(), 1000, 10000, None)
        .await
        .expect("danmaku");
    assert_eq!("lol", danmaku.items[0].text);
    assert_eq!(1200, danmaku.items[0].at_ms);
    assert_eq!(Some("9000".to_string()), danmaku.next_cursor);
    assert!(!danmaku.at_end);
}

#[tokio::test]
async fn real_engine_diagnostics_are_offline_safe() {
    let _guard = seam().await;
    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");
    let snapshot = engine.diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(snapshot.app_version, env!("CARGO_PKG_VERSION"));
    assert_eq!(snapshot.active_streams, 0);
}

#[tokio::test]
async fn every_engine_method_is_dispatchable() {
    let _guard = seam().await;
    let methods = [
        "init",
        "home_feed",
        "discover_categories",
        "discover_feed",
        "search",
        "suggest",
        "ranking",
        "series_detail",
        "related_works",
        "producer_works",
        "resolve_stream",
        "start_stream_proxy",
        "prewarm_stream_proxy",
        "stop_stream_proxy",
        "image_proxy_url",
        "start_phone_input",
        "poll_phone_input",
        "stop_phone_input",
        "comments",
        "timed_danmaku",
        "qr_begin",
        "qr_poll",
        "account_profile",
        "cloud_favorites",
        "cloud_history",
        "cloud_reservations",
        "set_cloud_favorite",
        "reserve_upcoming",
        "upload_cloud_progress",
        "reset_device_identity",
        "diagnostics_snapshot",
        "clear_image_cache",
    ];

    for method in methods {
        // `upload_cloud_progress` validates its nested DTO before dispatch, so it
        // needs a well-formed payload to reach the engine at all.
        let args = if method == "upload_cloud_progress" {
            r#"{"progress":{"series_id":"1","episode_id":"2","vid_index":1,
                 "current_play_ms":0,"total_ms":0,"progress_rate":0.0,
                 "read_timestamp_ms":0},"episode_count":1}"#
                .to_string()
        } else {
            "{}".to_string()
        };
        // Another test may have registered a fake engine on this shared seam, so
        // either outcome is fine; what matters is that every method dispatches.
        if let Err(error) = call(method.to_string(), args).await {
            assert!(
                !error.contains("unsupported engine method"),
                "{method} has no dispatch arm: {error}"
            );
        }
    }
}
