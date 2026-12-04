// SPDX-License-Identifier: GPL-3.0-only
//! Wave 2 / S6 wiring tests: cover-cache separation, filtered-discover and
//! ranking page caching (including cursor continuity), and the static phone
//! input listener. Every upstream is a local `wiremock`; no live vendor calls.

use std::path::Path;

use redfruit_ffi::api;
use redfruit_ffi::dto::DiscoverFilterSelectionDto;
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

static SEAM: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// These tests share one process-global engine and upstream environment
/// variables, so they must not run concurrently.
async fn seam() -> tokio::sync::MutexGuard<'static, ()> {
    SEAM.lock().await
}

fn temp_cache(tag: &str) -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!(
        "redfruit-s6-{tag}-{}-{:?}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    std::fs::create_dir_all(&dir).expect("temp cache dir");
    dir
}

fn register_mock() -> Mock {
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"1905892595378491","install_id":"1905892595382587","device_token":"t"}"#,
        ))
}

async fn init_upstreams(server: &MockServer, cache: &Path) {
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );
    register_mock().mount(server).await;
    api::init(cache.to_string_lossy().to_string(), None)
        .await
        .expect("init");
}

fn clear_env() {
    std::env::remove_var("REDFRUIT_API_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

fn selection(group_type: &str, option_id: &str) -> DiscoverFilterSelectionDto {
    DiscoverFilterSelectionDto {
        group_type: group_type.to_string(),
        option_id: option_id.to_string(),
    }
}

const DISCOVER_PATH: &str = "/reading/distribution/category/landpage/v1/";
const RANK_PATH: &str = "/reading/bookapi/bookmall/cell/change/v1/";

fn discover_body(id: &str, title: &str) -> String {
    format!(
        r#"{{"code":0,"data":{{"video_data":[{{"series_id":"{id}","series_name":"{title}","episode_cnt":12}}],"has_more":true,"next_offset":24,"session_id":"discover-session","selector_rows":[{{"type":"genre","items":[{{"selector_item_id":"romance","show_name":"爱情"}}]}},{{"type":"sort","items":[{{"selector_item_id":"hot","show_name":"热门"}}]}}]}}}}"#
    )
}

async fn hit_count(server: &MockServer, request_path: &'static str) -> usize {
    server
        .received_requests()
        .await
        .expect("requests")
        .into_iter()
        .filter(|request| request.url.path() == request_path)
        .count()
}

#[tokio::test]
async fn discover_filtered_uses_a_canonical_cache_and_force_refresh_bypasses_it() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    let cache = temp_cache("discover");
    init_upstreams(&server, &cache).await;

    Mock::given(method("POST"))
        .and(path(DISCOVER_PATH))
        .respond_with(
            ResponseTemplate::new(200).set_body_string(discover_body("9001", "Cached Drama")),
        )
        .expect(2)
        .mount(&server)
        .await;

    let first = api::discover_filtered(
        vec![selection("genre", "romance"), selection("sort", "hot")],
        1,
        None,
        false,
    )
    .await
    .expect("first discover page");
    assert_eq!(vec!["9001"], first.items.iter().map(|c| c.id.as_str()).collect::<Vec<_>>());
    assert_eq!(2, first.groups.len());

    // Same selections in a different order canonicalise to the same cache key.
    let cached = api::discover_filtered(
        vec![selection("sort", "hot"), selection("genre", "romance")],
        1,
        None,
        false,
    )
    .await
    .expect("cached discover page");
    assert_eq!(first, cached);
    assert_eq!(1, hit_count(&server, DISCOVER_PATH).await);

    // A pull-to-refresh re-asks upstream and replaces the entry.
    let refreshed = api::discover_filtered(
        vec![selection("genre", "romance"), selection("sort", "hot")],
        1,
        None,
        true,
    )
    .await
    .expect("force-refreshed discover page");
    assert_eq!(first, refreshed);
    assert_eq!(2, hit_count(&server, DISCOVER_PATH).await);

    clear_env();
}

fn rank_body(id: &str, title: &str, next_offset: i64) -> String {
    serde_json::json!({
        "code": 0,
        "data": {
            "cell_view": {
                "cell_data": [{
                    "video_data": [{
                        "series_id": id,
                        "series_name": title,
                        "episode_cnt": 10
                    }]
                }]
            },
            "has_more": true,
            "next_offset": next_offset,
            "session_id": "rank-session"
        }
    })
    .to_string()
}

#[tokio::test]
async fn ranking_page_cache_restores_the_cursor_for_the_next_page() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    let cache = temp_cache("ranking");
    init_upstreams(&server, &cache).await;

    Mock::given(method("GET"))
        .and(path(RANK_PATH))
        .and(query_param("offset", "0"))
        .respond_with(ResponseTemplate::new(200).set_body_string(rank_body("8101", "Rank One", 20)))
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(RANK_PATH))
        .and(query_param("offset", "20"))
        .and(query_param("session_id", "rank-session"))
        .and(query_param("filter_ids", "8101"))
        .respond_with(
            ResponseTemplate::new(200).set_body_string(rank_body("8102", "Rank Two", 40)),
        )
        .expect(1)
        .mount(&server)
        .await;

    let first = api::ranking("all".into(), None, 1)
        .await
        .expect("first ranking page");
    assert_eq!(vec!["8101"], first.items.iter().map(|c| c.id.as_str()).collect::<Vec<_>>());

    // The second read is served from the cache, not from wiremock.
    let cached = api::ranking("all".into(), None, 1)
        .await
        .expect("cached ranking page");
    assert_eq!(first, cached);
    assert_eq!(1, hit_count(&server, RANK_PATH).await);

    // Page 2 still resumes with page 1's offset, session and seen ids because
    // the cache hit restored `rank_cursor`.
    let second = api::ranking("all".into(), None, 2)
        .await
        .expect("second ranking page");
    assert_eq!(vec!["8102"], second.items.iter().map(|c| c.id.as_str()).collect::<Vec<_>>());
    assert_eq!(2, hit_count(&server, RANK_PATH).await);

    clear_env();
}

#[tokio::test]
async fn clear_image_cache_keeps_covers_but_clear_cover_cache_frees_them() {
    let _guard = seam().await;
    let cache = temp_cache("covers");
    let cover_dir = cache.join("cover_cache");
    let legacy_dir = cache.join("img_cache");
    std::fs::create_dir_all(&cover_dir).expect("cover dir");
    std::fs::create_dir_all(&legacy_dir).expect("legacy image dir");
    std::fs::write(cover_dir.join("seed.bin"), vec![7u8; 64]).expect("cover bytes");
    std::fs::write(legacy_dir.join("seed.bin"), vec![9u8; 32]).expect("legacy bytes");

    api::init(cache.to_string_lossy().to_string(), None)
        .await
        .expect("init");

    let before = api::diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(64, before.cover_cache_bytes);
    assert_eq!(32, before.cache_bytes);

    let freed = api::clear_image_cache().await.expect("clear image cache");
    assert_eq!(32, freed);
    let snapshot = api::diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(64, snapshot.cover_cache_bytes, "covers must survive a storage clear");
    assert_eq!(0, snapshot.cache_bytes);

    let cover_freed = api::clear_cover_cache().await.expect("clear cover cache");
    assert_eq!(64, cover_freed);
    let snapshot = api::diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(0, snapshot.cover_cache_bytes);
}

fn loopback_form(session_url: &str) -> String {
    let parsed = reqwest::Url::parse(session_url).expect("session url");
    let port = parsed.port().expect("session port");
    let path = parsed.path().trim_start_matches('/');
    format!("http://127.0.0.1:{port}/{path}")
}

#[tokio::test]
async fn phone_input_reuses_a_live_listener_and_poll_drains_to_the_latest_query() {
    let _guard = seam().await;
    api::stop_phone_input().await.expect("clean slate");

    let first = api::start_phone_input("192.168.1.50".to_string())
        .await
        .expect("first session");
    let reused = api::start_phone_input("192.168.1.50".to_string())
        .await
        .expect("reused session");
    assert_eq!(first.token, reused.token);
    assert_eq!(first.url, reused.url, "same LAN IP must keep the same URL/port");

    let form = loopback_form(&first.url);
    let client = reqwest::Client::new();
    for query in ["one", "two", "latest"] {
        let submitted = client
            .post(format!("{form}/submit"))
            .header("content-type", "application/x-www-form-urlencoded")
            .body(format!("query={query}"))
            .send()
            .await
            .expect("submit reachable");
        assert_eq!(200, submitted.status().as_u16());
    }
    assert_eq!(
        "latest",
        api::poll_phone_input(first.token.clone())
            .await
            .expect("poll")
            .expect("a query arrived")
            .query
            .expect("query")
            .query
    );
    assert_eq!(
        None,
        api::poll_phone_input(first.token.clone())
            .await
            .expect("poll drained")
    );

    // A different LAN IP stops the old listener and starts a fresh one.
    let other = api::start_phone_input("10.0.0.5".to_string())
        .await
        .expect("different session");
    assert!(other.url.starts_with("http://10.0.0.5:"), "{}", other.url);
    let old_port = reqwest::Url::parse(&first.url)
        .expect("first url")
        .port()
        .expect("first port");
    let new_port = reqwest::Url::parse(&other.url)
        .expect("other url")
        .port()
        .expect("other port");
    assert_eq!(old_port, new_port, "the static port is reused after a switch");

    api::stop_phone_input().await.expect("stop");
}
