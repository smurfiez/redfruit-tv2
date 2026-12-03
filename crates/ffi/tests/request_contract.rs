// SPDX-License-Identifier: GPL-3.0-only
//! Request-contract tests for the catalog layer.
//!
//! These assert the REQUEST the engine emits — query string and headers — not
//! just the parsed response. The app once shipped with offline fixtures that
//! only encoded the app's own (wrong) URLs, so a home call could silently revert
//! to a bare `?page=1` with no vendor params and every "passing" test would miss
//! it. Each test here reads `MockServer::received_requests()` after the call and
//! fails loudly if a catalog request ever drops back to a bare path.
//!
//! Every test is offline: `REDFRUIT_API_BASE` (and `REDFRUIT_DEVICE_BASE` for
//! the guest-backed calls) is pointed at a local wiremock server and nothing
//! leaves the machine. All five catalog calls — home, detail, search, suggest
//! and ranking — run end-to-end through `RealEngine`. `ensure_guest` honors
//! `REDFRUIT_DEVICE_BASE`, so the anonymous registration the guest-backed calls
//! need is redirected to the local mock (`POST /service/2/device_register/`) and
//! the real search/suggest/ranking request is asserted as it arrives.

use redfruit_engine::catalog::home::TAB_PATH;
use redfruit_engine::catalog::vendor;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};

use redfruit_ffi::engine::EngineApi;
use redfruit_ffi::real_engine::RealEngine;

/// Serializes the tests in this binary: they mutate the process-global
/// `REDFRUIT_API_BASE` env var, so they cannot run concurrently.
static SEAM: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

async fn seam() -> tokio::sync::MutexGuard<'static, ()> {
    SEAM.lock().await
}

fn header<'a>(request: &'a Request, name: &str) -> Option<&'a str> {
    request
        .headers
        .get(name)
        .and_then(|value| value.to_str().ok())
}

fn query_param(request: &Request, key: &str) -> Option<String> {
    request
        .url
        .query_pairs()
        .find(|(name, _)| name == key)
        .map(|(_, value)| value.into_owned())
}

fn has_signer_header(request: &Request) -> bool {
    ["x-gorgon", "x-khronos", "x-ladon", "x-argus"]
        .iter()
        .any(|name| header(request, name).is_some())
}

async fn recorded(server: &MockServer) -> Vec<Request> {
    server
        .received_requests()
        .await
        .expect("mock server should have recorded requests")
}

fn find_by_path<'a>(requests: &'a [Request], url_path: &str) -> &'a Request {
    requests
        .iter()
        .find(|r| r.url.path() == url_path)
        .unwrap_or_else(|| {
            let paths: Vec<&str> = requests.iter().map(|r| r.url.path()).collect();
            panic!("expected a request to {url_path}; recorded paths: {paths:?}");
        })
}

/// Mount the anonymous-registration reply `ensure_guest` reads. `device_id` /
/// `install_id` come from here and are echoed on the guest-backed catalog calls;
/// `cdid` / `openudid` are minted fresh at registration, so they are asserted as
/// present-but-random rather than exact.
fn mount_register(server: &MockServer) -> impl std::future::Future<Output = ()> + '_ {
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"1914665926949008","install_id":"1914665927461008","device_token":"t"}"#,
        ))
        .mount(server)
}

/// The home feed must carry the full vendor parameter set, never a bare
/// `?page=1`. This is the regression that originally shipped: offline fixtures
/// encoded the app's own wrong URL, so the broken request looked green.
#[tokio::test]
async fn home_request_carries_vendor_params_not_bare_page() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path(TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":{"tab_item":[{"tab_type":16,"session_id":"sess",
              "cell_data":[{"cell_data":[{"video_data":[
                {"series_id":"1004","series_title":"Live Drama","series_cover":"https://cdn.test/c.jpg"}
              ]}]}]}]}}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    let engine = RealEngine::new().expect("engine");
    let _ = engine.home_feed(1, None).await;

    let requests = recorded(&server).await;
    let request = find_by_path(&requests, TAB_PATH);
    assert_eq!(request.method.as_str(), "GET");
    assert_eq!(request.url.path(), TAB_PATH);

    // The vendor param set — the fields that distinguish a real catalog call
    // from a bare `?page=1`.
    assert_eq!(query_param(request, "aid"), Some("8662".to_string()));
    assert_eq!(query_param(request, "tab_type"), Some("16".to_string()));
    assert_eq!(query_param(request, "offset"), Some("0".to_string()));
    assert_eq!(
        query_param(request, "client_req_type"),
        Some("1".to_string())
    );
    assert!(
        query_param(request, "_rticket").is_some(),
        "home feed must carry a fresh _rticket"
    );
    assert!(
        query_param(request, "page").is_none(),
        "home feed must never revert to a bare page param; full query: {}",
        request.url.query().unwrap_or("")
    );

    // Catalog headers.
    let ua = header(request, "user-agent").expect("user-agent header");
    assert!(
        ua.contains("com.phoenix.read"),
        "unexpected User-Agent: {ua}"
    );
    let lang = header(request, "accept-language").expect("accept-language header");
    assert!(lang.contains("zh-CN"), "unexpected Accept-Language: {lang}");
}

/// Search validates the registered identity and the device fingerprint, and the
/// request is signed. A reversion to an unsigned/identity-less request (or to
/// `q` instead of `query`) must fail here.
#[tokio::test]
async fn search_request_is_signed_and_carries_identity_and_fingerprint() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"code":0,"data":{}}"#))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let _ = engine.search("完美".into(), 1).await;

    let requests = recorded(&server).await;
    let request = find_by_path(&requests, "/reading/bookapi/search/tab/v");
    assert_eq!(query_param(request, "query"), Some("完美".to_string()));
    assert_eq!(query_param(request, "tab_type"), Some("11".to_string()));
    assert_eq!(
        query_param(request, "use_correct"),
        Some("true".to_string())
    );
    assert_eq!(
        query_param(request, "device_id"),
        Some("1914665926949008".to_string())
    );
    assert_eq!(
        query_param(request, "iid"),
        Some("1914665927461008".to_string())
    );
    assert!(
        query_param(request, "cdid").is_some_and(|v| !v.is_empty()),
        "search request must carry a non-empty cdid minted at registration"
    );
    assert!(
        query_param(request, "openudid").is_some_and(|v| !v.is_empty()),
        "search request must carry a non-empty openudid minted at registration"
    );
    assert!(
        has_signer_header(request),
        "search request must carry a signer header (x-gorgon/x-khronos/x-ladon/x-argus)"
    );
}

/// Suggestions use `q`, never `query` (search uses `query`). Swapping them makes
/// the vendor answer `PARAM_INVALID`.
#[tokio::test]
async fn suggest_request_uses_q_not_query() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;
    Mock::given(method("GET"))
        .respond_with(
            ResponseTemplate::new(200).set_body_string(r#"{"data":{"suggest_words":[]}}"#),
        )
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let _ = engine.suggest("dr".into()).await;

    let requests = recorded(&server).await;
    let request = find_by_path(&requests, "/reading/bookapi/search/suggest/v1/");
    assert_eq!(query_param(request, "q"), Some("dr".to_string()));
    assert!(
        query_param(request, "query").is_none(),
        "suggest must use q, not query; full query: {}",
        request.url.query().unwrap_or("")
    );
}

/// The ranking page is a bookmall cell read on a fixed cell id, not a generic
/// feed path.
#[tokio::test]
async fn ranking_request_uses_rank_cell() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"code":0,"data":{}}"#))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let _ = engine
        .ranking("all".into(), Some("ranklist_hot_play_sc".into()), 1)
        .await;

    let requests = recorded(&server).await;
    let request = find_by_path(&requests, "/reading/bookapi/bookmall/cell/change/v1/");
    assert_eq!(
        query_param(request, "cell_id"),
        Some(vendor::SHORT_RANK_CELL.to_string())
    );
    assert_eq!(query_param(request, "tab_type"), Some("26".to_string()));
    assert_eq!(
        query_param(request, "selected_items"),
        Some("all".to_string())
    );
    assert_eq!(
        query_param(request, "sub_selected_items"),
        Some("ranklist_hot_play_sc".to_string())
    );
    assert_eq!(
        query_param(request, "client_template"),
        Some("2".to_string())
    );
}

/// `ranking_boards` parses the server-published outer content rows and inner
/// boards from the signed bookmall cell response.
#[tokio::test]
async fn ranking_boards_parses_outer_and_inner_boards_over_rank_cell() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookmall/cell/change/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(include_str!(
            "../../engine/tests/fixtures/ranking_cell_change.json"
        )))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let selector = engine
        .ranking_boards("all".into())
        .await
        .expect("ranking boards");
    assert_eq!(selector.outer_selected_id, "all");
    assert_eq!(selector.outer.len(), 5);
    assert_eq!(selector.inner.len(), 8);
    assert_eq!(selector.inner[0].id, "ranklist_hot_sc");
    assert!(selector.inner[0].selected);

    let requests = recorded(&server).await;
    let request = find_by_path(&requests, "/reading/bookapi/bookmall/cell/change/v1/");
    assert_eq!(
        query_param(request, "selected_items"),
        Some("all".to_string())
    );
    assert!(has_signer_header(request));
}

/// Discover landpage POST must carry vendor catalog query params (`aid`,
/// `version_code`, `device_id`, `iid`, `_rticket`) and signer headers; an empty
/// query string causes upstream rejection.
#[tokio::test]
async fn discover_feed_post_carries_vendor_catalog_params() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;
    Mock::given(method("POST"))
        .and(path(vendor::DISCOVER_LANDPAGE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(include_str!(
            "../../engine/tests/fixtures/discover_feed_live.json"
        )))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let page = engine
        .discover_feed("all".into(), None, 1, None)
        .await
        .expect("discover feed");
    assert!(!page.items.is_empty());

    let requests = recorded(&server).await;
    let request = find_by_path(&requests, vendor::DISCOVER_LANDPAGE_PATH);
    assert_eq!(request.method.as_str(), "POST");
    assert_eq!(query_param(request, "aid"), Some("8662".to_string()));
    assert!(
        query_param(request, "version_code").is_some_and(|v| !v.is_empty()),
        "discover_feed must carry version_code"
    );
    assert_eq!(
        query_param(request, "device_id"),
        Some("1914665926949008".to_string())
    );
    assert_eq!(
        query_param(request, "iid"),
        Some("1914665927461008".to_string())
    );
    assert!(query_param(request, "_rticket").is_some());
    assert!(has_signer_header(request));
}

/// `series_detail` reads `multi-detail/v1` with `book_type=2` (short drama). The
/// host override (`REDFRUIT_API_BASE`) replaces the detail host in tests, so we
/// assert path + query rather than the host.
#[tokio::test]
async fn detail_request_uses_path_and_book_type() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    // A body that already carries episodes keeps the call offline: `RealEngine`
    // only fetches the episode directory (guest-backed) when the list is empty.
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/multi-detail/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"id":"123","title":"T","total_episodes":1,"episodes":[{"id":"e1","number":1,"title":"One"}]}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    let engine = RealEngine::new().expect("engine");
    let _ = engine.series_detail("123".into()).await;

    let requests = recorded(&server).await;
    let request = find_by_path(&requests, "/reading/bookapi/multi-detail/v1/");
    assert!(request
        .url
        .path()
        .contains("/reading/bookapi/multi-detail/v1/"));
    assert_eq!(query_param(request, "book_id"), Some("123".to_string()));
    assert_eq!(query_param(request, "book_type"), Some("2".to_string()));
}

/// Producer tab and works POSTs need the same signed catalog query as the live
/// CLI. Omitting it makes upstream reject both requests with business code -1.
#[tokio::test]
async fn producer_profile_posts_carry_catalog_params() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/search/tab/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(include_str!(
            "../../engine/tests/fixtures/producer_search_celebrity.json"
        )))
        .mount(&server)
        .await;
    let works_path = vendor::user_works_path("3203354718897424");
    Mock::given(method("POST"))
        .and(path(works_path.clone()))
        .respond_with(ResponseTemplate::new(200).set_body_string(include_str!(
            "../../engine/tests/fixtures/producer_works_live.json"
        )))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let page = engine
        .producer_works("1841775693215755".into(), "星际动漫".into(), 1)
        .await
        .expect("producer works");
    assert_eq!(page.items.len(), 2);

    let requests = recorded(&server).await;
    let posts: Vec<&Request> = requests
        .iter()
        .filter(|request| request.url.path() == works_path)
        .collect();
    assert_eq!(posts.len(), 2, "tabs and works POSTs");
    for request in posts {
        assert_eq!(query_param(request, "aid"), Some("8662".to_string()));
        assert_eq!(
            query_param(request, "device_id"),
            Some("1914665926949008".to_string())
        );
        assert_eq!(
            query_param(request, "iid"),
            Some("1914665927461008".to_string())
        );
        assert!(query_param(request, "_rticket").is_some());
        assert!(has_signer_header(request));
    }
}

/// When `user/works` returns `{"code":0,"data":{}}` (no `data_list`) for a
/// named studio, `producer_works` must not fail early — it must fall back to
/// the signed name-search and surface verified studio works (or empty when none
/// match).
#[tokio::test]
async fn producer_works_falls_back_to_search_when_user_works_has_no_data_list() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/search/tab/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(include_str!(
            "../../engine/tests/fixtures/producer_search_celebrity.json"
        )))
        .mount(&server)
        .await;
    let works_path = vendor::user_works_path("3203354718897424");
    Mock::given(method("POST"))
        .and(path(works_path.clone()))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"code":0,"data":{}}"#))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let page = engine
        .producer_works("1841775693215755".into(), "星际动漫".into(), 1)
        .await
        .expect("producer works fallback should succeed instead of failing on missing data_list");
    let titles: Vec<&str> = page.items.iter().map(|c| c.title.as_str()).collect();
    assert_eq!(titles, vec!["星渊战纪", "神豪：从零开始"]);
}

/// The compiled-in vendor IDs are constants, not a registered playback
/// session. A fresh engine must register before its first player request and
/// sign that request with the server-issued identity.
#[tokio::test]
async fn playback_registers_instead_of_using_static_vendor_identity() {
    const PRIMARY_PATH: &str = "/novel/player/multi_video_model/preload/v1";
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":{"1004":{"1001":{"video_model":{"video_list":[
              {"codec_type":"h264","quality_desc":"720P","vwidth":720,"vheight":1280,"main_url":"https://cdn.test/1001.mp4"}
            ]}}}}}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_MODEL_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let ladder = engine
        .resolve_stream("1001".into(), true, 1080, false)
        .await
        .expect("stream ladder");
    assert_eq!(ladder.renditions.len(), 1);

    let requests = recorded(&server).await;
    assert_eq!(requests.len(), 2, "registration then primary model POST");
    assert_eq!(requests[0].url.path(), "/service/2/device_register/");
    let primary = find_by_path(&requests, PRIMARY_PATH);
    assert_eq!(
        query_param(primary, "device_id"),
        Some("1914665926949008".to_string())
    );
    assert_eq!(
        query_param(primary, "iid"),
        Some("1914665927461008".to_string())
    );
    assert_ne!(
        query_param(primary, "device_id"),
        Some("1905892595378490".to_string()),
        "the static vendor identity must never skip registration"
    );
}

#[tokio::test]
async fn discover_feed_paginates_with_top_level_offset_and_session() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_register(&server).await;

    // Page 1 (offset 0) -> returns next_offset 18 + session_id "sess-p1"
    Mock::given(method("POST"))
        .and(path(vendor::DISCOVER_LANDPAGE_PATH))
        .and(wiremock::matchers::body_partial_json(serde_json::json!({
            "offset": 0,
            "limit": 36,
            "session_id": ""
        })))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "has_more": true,
                "next_offset": 18,
                "session_id": "sess-p1",
                "video_data": [
                    {"series_id": "101", "title": "Page One Pick", "episode_cnt": 10}
                ]
            }
        })))
        .mount(&server)
        .await;

    // Page 2 (offset 18, session_id "sess-p1") -> returns next_offset 36
    Mock::given(method("POST"))
        .and(path(vendor::DISCOVER_LANDPAGE_PATH))
        .and(wiremock::matchers::body_partial_json(serde_json::json!({
            "offset": 18,
            "limit": 36,
            "session_id": "sess-p1"
        })))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "has_more": true,
                "next_offset": 36,
                "session_id": "sess-p1",
                "video_data": [
                    {"series_id": "202", "title": "Page Two Pick", "episode_cnt": 20}
                ]
            }
        })))
        .mount(&server)
        .await;

    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = RealEngine::new().expect("engine");
    let page1 = engine
        .discover_feed("all".into(), None, 1, None)
        .await
        .expect("page 1");
    assert_eq!(page1.items.len(), 1);
    assert_eq!(page1.items[0].id, "101");
    assert_eq!(page1.next_cursor.as_deref(), Some("18:sess-p1"));

    let page2 = engine
        .discover_feed("all".into(), None, 2, page1.next_cursor)
        .await
        .expect("page 2");
    assert_eq!(page2.items.len(), 1);
    assert_eq!(page2.items[0].id, "202");
    assert_eq!(page2.next_cursor.as_deref(), Some("36:sess-p1"));
}
