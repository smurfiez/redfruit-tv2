// SPDX-License-Identifier: GPL-3.0-only
// Wave 1 / S2: static LAN phone-input receiver (offline, loopback only).

use redfruit_engine::local_srv::phone_input::{
    start_phone_input, validate_lan_ipv4, DEFAULT_PORT, FALLBACK_PORT_RANGE, MAX_QUERY_CHARS,
    STATIC_TOKEN, TOKEN_CHARS,
};
use std::time::Duration;

fn client() -> reqwest::Client {
    reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .expect("client")
}

#[tokio::test]
async fn phone_input_binds_static_search_path_and_deterministic_port() {
    assert_eq!(18765, DEFAULT_PORT);
    assert_eq!(18765, *FALLBACK_PORT_RANGE.start());
    assert_eq!(18775, *FALLBACK_PORT_RANGE.end());
    assert_eq!("search", STATIC_TOKEN);
    assert_eq!(STATIC_TOKEN.len(), TOKEN_CHARS);

    let session = start_phone_input("192.168.1.42").await.expect("session");
    assert_eq!(STATIC_TOKEN, session.token());
    assert!(FALLBACK_PORT_RANGE.contains(&session.port()));
    assert_eq!(
        format!("http://192.168.1.42:{}/search", session.port()),
        session.url()
    );
    assert_eq!(
        format!("http://192.168.1.42:{}", session.port()),
        session.origin()
    );

    let root = client()
        .get(format!("http://127.0.0.1:{}/", session.port()))
        .send()
        .await
        .expect("root");
    assert_eq!(307, root.status().as_u16());
    assert_eq!(
        "/search",
        root.headers()
            .get(reqwest::header::LOCATION)
            .expect("location")
            .to_str()
            .expect("location text")
    );

    assert!(validate_lan_ipv4("192.168.1.42").is_ok());
    for public in ["8.8.8.8", "127.0.0.1", "172.32.0.1", "::1"] {
        assert!(validate_lan_ipv4(public).is_err(), "{public}");
        assert!(start_phone_input(public).await.is_err(), "{public}");
    }

    session.stop().await;
}

#[tokio::test]
async fn get_search_returns_form_with_submit_only_fetch_hook() {
    let session = start_phone_input("10.0.0.7").await.expect("session");
    let page = client()
        .get(format!("http://127.0.0.1:{}/search", session.port()))
        .send()
        .await
        .expect("form");
    assert_eq!(200, page.status().as_u16());
    assert_eq!(
        "no-store",
        page.headers()
            .get(reqwest::header::CACHE_CONTROL)
            .expect("cache-control")
    );
    let html = page.text().await.expect("html");
    assert!(html.contains("<input id=\"q\""), "search input");
    assert!(html.contains("type=\"search\""));
    assert!(html.contains(&format!("maxlength=\"{MAX_QUERY_CHARS}\"")));
    assert!(html.contains("action=\"/search/submit\""), "static submit path");
    assert!(html.contains("addEventListener('submit'"), "submit handler");
    assert!(
        html.contains("addEventListener('input'"),
        "debounced typing auto-search"
    );
    assert!(html.contains("350"), "350 ms input debounce");
    assert!(html.contains("fetch('/search/submit'"), "fetch hook");
    assert!(html.contains("X-Requested-With"), "fetch marker header");
    assert!(html.contains("id=\"status\""), "inline status pill");
    assert!(html.contains("autofocus") && html.contains("prefers-color-scheme"));
    assert!(html.contains("id=\"results\""), "results container");
    assert!(html.contains("/search/results"), "results poll endpoint");
    assert!(html.contains("/search/play"), "play endpoint");
    assert!(
        html.contains("Results appear here. Tap a series to play it on the TV."),
        "empty-state copy"
    );
    assert!(html.contains("电视未响应") && html.contains("TV not responding"));
    assert!(html.contains("' eps'"), "episode count label");
    assert!(
        !html.contains("only works while the phone-input panel is open"),
        "the page is no longer bound to the TV panel"
    );
    assert!(!html.contains("页面仅在电视的手机输入窗口打开期间有效"));
    assert!(!html.contains("innerHTML"), "vendor text is textContent-only");

    // No-JS fallback: the form comes back with an inline status, never a
    // dead-end page, and the query is still delivered.
    let mut queries = session.subscribe_queries();
    let fallback = client()
        .post(format!("http://127.0.0.1:{}/search/submit", session.port()))
        .header("accept", "text/html")
        .body("query=dark%20comedy")
        .send()
        .await
        .expect("fallback submit");
    assert_eq!(200, fallback.status().as_u16());
    assert_eq!(
        "no-store",
        fallback
            .headers()
            .get(reqwest::header::CACHE_CONTROL)
            .expect("cache-control")
    );
    let html = fallback.text().await.expect("fallback html");
    assert!(html.contains("已发送到电视"), "inline sent status");
    assert!(html.contains("<input id=\"q\""), "form remains after submit");
    assert!(html.contains("<form"), "form remains after submit");
    let delivered = tokio::time::timeout(Duration::from_secs(2), queries.recv())
        .await
        .expect("query broadcast")
        .expect("query value");
    assert_eq!("dark comedy", delivered.query);
    assert_eq!(1, delivered.seq);

    session.stop().await;
}

#[tokio::test]
async fn fetch_submit_returns_json_and_delivers_query() {
    let session = start_phone_input("172.16.4.9").await.expect("session");
    let mut queries = session.subscribe_queries();
    let response = client()
        .post(format!("http://127.0.0.1:{}/search/submit", session.port()))
        .header("x-requested-with", "fetch")
        .header("accept", "application/json, text/plain, */*")
        .header("origin", session.origin())
        .body("query=%E4%B8%AD%E6%96%87%20%E5%89%A7")
        .send()
        .await
        .expect("fetch submit");
    assert_eq!(200, response.status().as_u16());
    assert_eq!(
        "no-store",
        response
            .headers()
            .get(reqwest::header::CACHE_CONTROL)
            .expect("cache-control")
    );
    let body: serde_json::Value = response.json().await.expect("json body");
    assert_eq!(
        serde_json::json!({ "ok": true, "query": "中文 剧", "seq": 1 }),
        body
    );
    let delivered = tokio::time::timeout(Duration::from_secs(2), queries.recv())
        .await
        .expect("query broadcast")
        .expect("query value");
    assert_eq!("中文 剧", delivered.query);
    assert_eq!(1, delivered.seq);

    // `Accept: application/json` alone selects JSON too.
    let accepted = client()
        .post(format!("http://127.0.0.1:{}/search/submit", session.port()))
        .header("accept", "application/json")
        .body("query=second")
        .send()
        .await
        .expect("json submit");
    assert_eq!(200, accepted.status().as_u16());
    let value: serde_json::Value = accepted.json().await.expect("json body");
    assert_eq!(
        serde_json::json!({ "ok": true, "query": "second", "seq": 2 }),
        value
    );

    session.stop().await;
}

#[tokio::test]
async fn sequential_submits_all_succeed_and_deliver_in_order() {
    let session = start_phone_input("192.168.50.2").await.expect("session");
    let mut queries = session.subscribe_queries();
    for (index, query) in ["first", "second", "first"].into_iter().enumerate() {
        let response = client()
            .post(format!("http://127.0.0.1:{}/search/submit", session.port()))
            .header("x-requested-with", "fetch")
            .body(format!("query={query}"))
            .send()
            .await
            .expect("submit");
        assert_eq!(200, response.status().as_u16(), "{query}");
        let body: serde_json::Value = response.json().await.expect("json");
        assert_eq!(
            serde_json::json!({ "ok": true, "query": query, "seq": index + 1 }),
            body
        );
    }
    for expected in ["first", "second", "first"] {
        let delivered = tokio::time::timeout(Duration::from_secs(2), queries.recv())
            .await
            .expect("query broadcast")
            .expect("query value");
        assert_eq!(expected, delivered.query);
    }
    session.stop().await;
}

#[tokio::test]
async fn cross_origin_submit_is_forbidden() {
    let session = start_phone_input("192.168.1.77").await.expect("session");
    let mut queries = session.subscribe_queries();
    let response = client()
        .post(format!("http://127.0.0.1:{}/search/submit", session.port()))
        .header("origin", "http://evil.example")
        .body("query=hello")
        .send()
        .await
        .expect("cross-origin submit");
    assert_eq!(403, response.status().as_u16());
    assert!(queries.try_recv().is_err(), "rejected query must not broadcast");
    session.stop().await;
}

#[tokio::test]
async fn wrong_token_path_is_not_found() {
    let session = start_phone_input("10.20.30.40").await.expect("session");
    let root = format!("http://127.0.0.1:{}", session.port());
    let get = client()
        .get(format!("{root}/not-search"))
        .send()
        .await
        .expect("wrong form path");
    assert_eq!(404, get.status().as_u16());
    let post = client()
        .post(format!("{root}/not-search/submit"))
        .body("query=hello")
        .send()
        .await
        .expect("wrong submit path");
    assert_eq!(404, post.status().as_u16());
    session.stop().await;
}
