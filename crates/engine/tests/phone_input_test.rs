// SPDX-License-Identifier: GPL-3.0-only
// Wave 1 / S2: static LAN phone-input receiver (offline, loopback only).

use redfruit_engine::local_srv::phone_input::{
    start_phone_input, validate_lan_ipv4, PhoneInputSession, PhoneResultItem, DEFAULT_PORT,
    FALLBACK_PORT_RANGE, MAX_QUERY_CHARS, STATIC_TOKEN, TOKEN_CHARS,
};
use std::sync::Arc;
use std::time::Duration;

fn client() -> reqwest::Client {
    reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .expect("client")
}

fn result_item(title: &str) -> PhoneResultItem {
    PhoneResultItem {
        series_id: "s1".to_string(),
        title: title.to_string(),
        cover_url: "https://p3-reading-sign.fqnovelpic.com/novel-pic/cover.jpg".to_string(),
        episode_count: 12,
        first_episode_id: "s1-e1".to_string(),
    }
}

/// POST one fetch-style query and return the seq the handler claimed for it.
async fn submit_query(session: &PhoneInputSession, query: &str) -> u32 {
    let url = format!("http://127.0.0.1:{}/search/submit", session.port());
    let response = client()
        .post(url)
        .header("x-requested-with", "fetch")
        .header("origin", session.origin().to_string())
        .body(format!("query={query}"))
        .send()
        .await
        .expect("submit");
    assert_eq!(200, response.status().as_u16(), "{query}");
    let body: serde_json::Value = response.json().await.expect("submit json");
    assert_eq!(Some(query), body["query"].as_str());
    body["seq"].as_u64().expect("seq in the submit answer") as u32
}

async fn results_snapshot(session: &PhoneInputSession) -> serde_json::Value {
    let url = format!("http://127.0.0.1:{}/search/results", session.port());
    client()
        .get(url)
        .send()
        .await
        .expect("results")
        .json()
        .await
        .expect("results json")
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
        !html.contains("addEventListener('input'"),
        "typing alone never searches; only the button or Enter submits"
    );
    assert!(!html.contains("350"), "no typing debounce");
    assert!(
        html.contains("lastSeq"),
        "results are matched by submit seq"
    );
    assert!(
        html.contains("if (signature === lastRender) return;"),
        "an unchanged snapshot never rebuilds the cover list"
    );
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

/// A 红果 share message carries the drama title in 《…》 plus a link and promo
/// copy; pasting the whole message must search the title, not the blob.
#[tokio::test]
async fn submit_searches_the_title_inside_a_shared_message() {
    let session = start_phone_input("192.168.4.4").await.expect("session");
    let mut queries = session.subscribe_queries();
    let share = "漫剧《我重生五八年：带上家人过好日子》 - 免费好剧，尽在红果\n点击链接打开👉https://novelquickapp.com/s/zbJWauKWupo/\n复制本条消息后，打开「红果短剧App」后免费看全集~";
    let response = client()
        .post(format!("http://127.0.0.1:{}/search/submit", session.port()))
        .header("x-requested-with", "fetch")
        .header("origin", session.origin())
        .body(format!("query={}", urlencoding::encode(share)))
        .send()
        .await
        .expect("share submit");
    assert_eq!(200, response.status().as_u16());
    let body: serde_json::Value = response.json().await.expect("json body");
    assert_eq!(
        Some("我重生五八年：带上家人过好日子"),
        body["query"].as_str(),
        "the answer tells the page what actually ran"
    );

    let delivered = tokio::time::timeout(Duration::from_secs(2), queries.recv())
        .await
        .expect("query broadcast")
        .expect("query value");
    assert_eq!("我重生五八年：带上家人过好日子", delivered.query);

    let snapshot = results_snapshot(&session).await;
    assert_eq!(
        Some("我重生五八年：带上家人过好日子"),
        snapshot["query"].as_str(),
        "the phone sees the searched title, not the pasted blob"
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

/// A late answer from an abandoned query must not bury the newest one: the
/// newest seq owns the snapshot, so publishing the older seq is refused and the
/// page still reaches `ready` with the query the user is actually waiting for.
#[tokio::test]
async fn late_results_from_an_older_submit_cannot_bury_the_newest_seq() {
    let session = start_phone_input("192.168.71.5").await.expect("session");
    let first = submit_query(&session, "first").await;
    let second = submit_query(&session, "second").await;
    assert_eq!((1, 2), (first, second));

    // The answers land out of order: the newest query is published first, then
    // the abandoned query's results arrive late.
    assert!(
        session
            .publish_results(second, vec![result_item("Second Drama")], None)
            .await,
        "the newest seq owns the snapshot"
    );
    assert!(
        !session
            .publish_results(first, vec![result_item("First Drama")], None)
            .await,
        "an older seq is stale and must not overwrite the snapshot"
    );

    let snapshot = results_snapshot(&session).await;
    assert_eq!(Some("ready"), snapshot["state"].as_str());
    assert_eq!(Some("second"), snapshot["query"].as_str());
    let titles: Vec<&str> = snapshot["items"]
        .as_array()
        .expect("items")
        .iter()
        .filter_map(|item| item["title"].as_str())
        .collect();
    assert_eq!(vec!["Second Drama"], titles);

    session.stop().await;
}

/// The invariant the submit fix enforces: seq numbers are claimed under the
/// snapshot lock, so the highest seq always owns the snapshot. Before the fix a
/// submit claimed its seq first and only then took the lock, so an OS preemption
/// in between could publish the older snapshot last; every answer was then
/// rejected as stale and the page sat on "searching" forever. This burst runs
/// the real handlers and catches any regression that puts work back between the
/// seq claim and the snapshot write.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn overlapping_submits_keep_the_newest_seq_in_the_snapshot() {
    const SUBMITS: u32 = 32;
    let session = start_phone_input("192.168.71.6").await.expect("session");
    let origin = session.origin().to_string();
    let url = format!("http://127.0.0.1:{}/search/submit", session.port());
    // Release every POST at the same instant so the handlers genuinely overlap.
    let start = Arc::new(tokio::sync::Barrier::new(SUBMITS as usize));

    let mut pending = Vec::new();
    for index in 0..SUBMITS {
        let url = url.clone();
        let origin = origin.clone();
        let start = Arc::clone(&start);
        pending.push(tokio::spawn(async move {
            let query = format!("q{index}");
            let client = client();
            start.wait().await;
            let response = client
                .post(url)
                .header("x-requested-with", "fetch")
                .header("origin", origin)
                .body(format!("query={query}"))
                .send()
                .await
                .expect("submit");
            assert_eq!(200, response.status().as_u16());
            let body: serde_json::Value = response.json().await.expect("submit json");
            let seq = body["seq"].as_u64().expect("seq in the submit answer") as u32;
            (seq, query)
        }));
    }
    let mut claimed = Vec::new();
    for handle in pending {
        claimed.push(handle.await.expect("submit task"));
    }
    claimed.sort_unstable();
    let seqs: Vec<u32> = claimed.iter().map(|(seq, _)| *seq).collect();
    assert_eq!(
        (1..=SUBMITS).collect::<Vec<u32>>(),
        seqs,
        "every submit claims exactly one seq"
    );
    let (newest, newest_query) = claimed.last().expect("a newest seq").clone();

    for (seq, _) in claimed.iter().filter(|(seq, _)| *seq != newest) {
        assert!(
            !session
                .publish_results(*seq, vec![result_item("Stale Drama")], None)
                .await,
            "seq {seq} is stale"
        );
    }
    assert!(
        session
            .publish_results(newest, vec![result_item("Newest Drama")], None)
            .await,
        "the newest seq owns the snapshot"
    );

    let snapshot = results_snapshot(&session).await;
    assert_eq!(Some("ready"), snapshot["state"].as_str());
    assert_eq!(Some(newest_query.as_str()), snapshot["query"].as_str());
    let titles: Vec<&str> = snapshot["items"]
        .as_array()
        .expect("items")
        .iter()
        .filter_map(|item| item["title"].as_str())
        .collect();
    assert_eq!(vec!["Newest Drama"], titles);

    session.stop().await;
}
