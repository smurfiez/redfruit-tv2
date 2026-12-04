// SPDX-License-Identifier: GPL-3.0-only
// Task 6 verification: LAN phone-input server (offline, loopback only).

use redfruit_engine::local_srv::phone_input::{
    start_phone_input, validate_lan_ipv4, PhoneResultItem, MAX_QUERY_CHARS, SSDP_DESCRIPTION,
    TOKEN_CHARS,
};
use std::time::Duration;

#[test]
fn phone_input_rejects_non_private_ip() {
    for accepted in ["10.0.0.8", "10.255.255.254", "172.16.0.1", "172.31.255.254", "192.168.1.5"] {
        assert!(validate_lan_ipv4(accepted).is_ok(), "{accepted} is RFC1918");
    }
    for rejected in [
        "127.0.0.1",
        "0.0.0.0",
        "8.8.8.8",
        "172.15.0.1",
        "172.32.0.1",
        "192.169.0.1",
        "169.254.1.1",
        "::1",
        "not-an-ip",
        "",
    ] {
        assert!(
            validate_lan_ipv4(rejected).is_err(),
            "{rejected} must be rejected"
        );
    }
}

#[tokio::test]
async fn phone_input_get_returns_html_and_post_delivers_query() {
    let session = start_phone_input("192.168.1.20").await.unwrap();
    assert_eq!(TOKEN_CHARS, session.token().chars().count());
    assert!(session.url().ends_with(&format!("/{}", session.token())));
    let port = session.port();
    let mut queries = session.subscribe_queries();

    let client = reqwest::Client::new();
    let page = client
        .get(format!("http://127.0.0.1:{port}/{}", session.token()))
        .send()
        .await
        .unwrap();
    assert_eq!(200, page.status().as_u16());
    let html = page.text().await.unwrap();
    assert!(html.contains("autofocus"), "input must be auto-focused");
    assert!(html.contains("prefers-color-scheme"), "dark mode support");
    assert!(html.contains("在电视上搜索"), "Chinese label");
    assert!(html.contains("Search on TV"), "English label");
    assert!(html.contains(&format!("/{}/submit", session.token())));
    assert!(html.contains(&format!("maxlength=\"{MAX_QUERY_CHARS}\"")));
    assert!(html.contains("id=\"results\""), "results container");
    assert!(
        html.contains(&format!("/{}/results", session.token())),
        "results poll endpoint"
    );
    assert!(
        html.contains(&format!("/{}/play", session.token())),
        "play endpoint"
    );
    assert!(
        html.contains("Results appear here. Tap a series to play it on the TV."),
        "empty-state copy"
    );
    assert!(html.contains("电视未响应") && html.contains("TV not responding"));
    assert!(!html.contains("innerHTML"), "vendor text is textContent-only");

    let accepted = client
        .post(format!(
            "http://127.0.0.1:{port}/{}/submit",
            session.token()
        ))
        .header("content-type", "application/x-www-form-urlencoded")
        .header("origin", session.origin())
        .body("query=%E4%B8%8D%E9%9C%B8%E7%9A%84%E5%A5%B3%E5%AD%A9+%20")
        .send()
        .await
        .unwrap();
    assert_eq!(200, accepted.status().as_u16());
    let delivered = tokio::time::timeout(std::time::Duration::from_secs(2), queries.recv())
        .await
        .expect("query broadcast")
        .expect("query value");
    assert_eq!(
        "不霸的女孩",
        delivered.query,
        "query is trimmed before broadcast"
    );
    assert_eq!(1, delivered.seq, "the first submit carries seq 1");

    // Absent Origin is what a same-origin browser post from the form carries.
    let without_origin = client
        .post(format!(
            "http://127.0.0.1:{port}/{}/submit",
            session.token()
        ))
        .body("query=dark%20comedy")
        .send()
        .await
        .unwrap();
    assert_eq!(200, without_origin.status().as_u16());
    let second = tokio::time::timeout(std::time::Duration::from_secs(2), queries.recv())
        .await
        .expect("query broadcast")
        .expect("query value");
    assert_eq!("dark comedy", second.query);
    assert_eq!(2, second.seq);

    // Empty and over-long queries are refused.
    for bad in ["query=", "query=%20%20"] {
        let response = client
            .post(format!(
                "http://127.0.0.1:{port}/{}/submit",
                session.token()
            ))
            .body(bad)
            .send()
            .await
            .unwrap();
        assert_eq!(400, response.status().as_u16(), "{bad}");
    }
    let too_long = format!("query={}", "a".repeat(MAX_QUERY_CHARS + 1));
    let response = client
        .post(format!(
            "http://127.0.0.1:{port}/{}/submit",
            session.token()
        ))
        .body(too_long)
        .send()
        .await
        .unwrap();
    assert_eq!(400, response.status().as_u16());

    // Unknown tokens are not served at all.
    let wrong = client
        .get(format!("http://127.0.0.1:{port}/not-the-token"))
        .send()
        .await
        .unwrap();
    assert_eq!(404, wrong.status().as_u16());

    session.stop().await;
}

#[tokio::test]
async fn phone_input_rejects_mismatched_origin_header_with_403() {
    let session = start_phone_input("192.168.1.21").await.unwrap();
    let port = session.port();
    let client = reqwest::Client::new();
    let submit = format!("http://127.0.0.1:{port}/{}/submit", session.token());

    for origin in [
        "http://evil.example".to_string(),
        format!("https://192.168.1.21:{port}"),
        format!("http://192.168.1.99:{port}"),
    ] {
        let response = client
            .post(&submit)
            .header("origin", origin.clone())
            .body("query=hello")
            .send()
            .await
            .unwrap();
        assert_eq!(403, response.status().as_u16(), "origin {origin}");
    }

    let exact = client
        .post(&submit)
        .header("origin", session.origin().to_string())
        .body("query=hello")
        .send()
        .await
        .unwrap();
    assert_eq!(200, exact.status().as_u16());

    session.stop().await;
}

#[tokio::test]
async fn phone_input_stop_closes_listener() {
    let session = start_phone_input("10.1.2.3").await.unwrap();
    let port = session.port();
    let client = reqwest::Client::new();
    let live = client
        .get(format!("http://127.0.0.1:{port}/{}", session.token()))
        .send()
        .await
        .unwrap();
    assert_eq!(200, live.status().as_u16());

    session.stop().await;

    let refused = tokio::net::TcpStream::connect(("127.0.0.1", port)).await;
    assert!(refused.is_err(), "listener must be closed after stop");
    assert!(client
        .get(format!("http://127.0.0.1:{port}/probe"))
        .send()
        .await
        .is_err());
}

#[test]
fn ssdp_description_is_well_formed() {
    assert!(SSDP_DESCRIPTION.contains("<root"));
    assert!(SSDP_DESCRIPTION.contains("Redfruit TV"));
}

fn cover_url() -> String {
    "https://p3-reading-sign.fqnovelpic.com/novel-pic/cover.jpg?width=300".to_string()
}

fn result_item(title: &str) -> PhoneResultItem {
    PhoneResultItem {
        series_id: "s1".to_string(),
        title: title.to_string(),
        cover_url: cover_url(),
        episode_count: 12,
        first_episode_id: "s1-e1".to_string(),
    }
}

async fn submit_alpha(session: &redfruit_engine::local_srv::PhoneInputSession) -> u32 {
    let submitted = reqwest::Client::new()
        .post(format!(
            "http://127.0.0.1:{}/{}/submit",
            session.port(),
            session.token()
        ))
        .header("origin", session.origin().to_string())
        .header("x-requested-with", "fetch")
        .header("accept", "application/json")
        .body("query=alpha")
        .send()
        .await
        .expect("submit");
    assert_eq!(200, submitted.status().as_u16());
    let body: serde_json::Value = submitted.json().await.expect("json answer");
    body["seq"].as_u64().expect("seq in the submit answer") as u32
}

async fn results_json(
    session: &redfruit_engine::local_srv::PhoneInputSession,
) -> (reqwest::StatusCode, Option<String>, serde_json::Value) {
    let response = reqwest::Client::new()
        .get(format!(
            "http://127.0.0.1:{}/{}/results",
            session.port(),
            session.token()
        ))
        .send()
        .await
        .expect("results");
    let status = response.status();
    let cache_control = response
        .headers()
        .get(reqwest::header::CACHE_CONTROL)
        .and_then(|value| value.to_str().ok())
        .map(str::to_string);
    let body = response.json().await.expect("results json");
    (status, cache_control, body)
}

#[tokio::test]
async fn phone_results_flow_round_trips() {
    let session = start_phone_input("192.168.1.30").await.unwrap();
    let mut queries = session.subscribe_queries();
    let seq = submit_alpha(&session).await;

    let delivered = tokio::time::timeout(Duration::from_secs(2), queries.recv())
        .await
        .expect("query broadcast")
        .expect("query value");
    assert_eq!("alpha", delivered.query);
    assert_eq!(seq, delivered.seq, "submit answer and broadcast agree");

    let (status, cache_control, loading) = results_json(&session).await;
    assert_eq!(200, status.as_u16());
    assert_eq!(Some("no-store".to_string()), cache_control);
    assert_eq!(Some(u64::from(seq)), loading["seq"].as_u64());
    assert_eq!(Some("loading"), loading["state"].as_str());
    assert_eq!(Some("alpha"), loading["query"].as_str());
    assert_eq!(0, loading["items"].as_array().unwrap().len());

    assert!(session
        .publish_results(seq, vec![result_item("Alpha Drama")], None)
        .await);

    let (_, _, ready) = results_json(&session).await;
    assert_eq!(Some("ready"), ready["state"].as_str());
    assert!(ready["error"].is_null());
    let items = ready["items"].as_array().unwrap();
    assert_eq!(1, items.len());
    assert_eq!(Some("s1"), items[0]["series_id"].as_str());
    assert_eq!(Some("Alpha Drama"), items[0]["title"].as_str());
    assert_eq!(Some(12), items[0]["episode_count"].as_u64());
    assert_eq!(Some("s1-e1"), items[0]["first_episode_id"].as_str());
    let cover = items[0]["cover"].as_str().expect("cover field");
    assert!(
        cover.starts_with(&format!("/{}/cover?u=", session.token())),
        "{cover}"
    );
    assert!(cover.contains("%3A%2F%2F"), "cover is percent-encoded: {cover}");

    session.stop().await;
}

#[tokio::test]
async fn phone_results_reject_a_stale_seq() {
    let session = start_phone_input("192.168.1.31").await.unwrap();
    let seq = submit_alpha(&session).await;

    assert!(!session.publish_results(seq - 1, vec![], None).await);
    let (_, _, stale) = results_json(&session).await;
    assert_eq!(Some("loading"), stale["state"].as_str());
    assert_eq!(0, stale["items"].as_array().unwrap().len());

    assert!(session.publish_results(seq, vec![], None).await);
    let (_, _, current) = results_json(&session).await;
    assert_eq!(Some("ready"), current["state"].as_str());

    session.stop().await;
}

#[tokio::test]
async fn phone_results_carry_errors_and_vendor_text() {
    let session = start_phone_input("192.168.1.32").await.unwrap();
    let seq = submit_alpha(&session).await;

    assert!(session
        .publish_results(seq, vec![], Some("upstream 429".to_string()))
        .await);
    let (_, _, failed) = results_json(&session).await;
    assert_eq!(Some("error"), failed["state"].as_str());
    assert_eq!(Some("upstream 429"), failed["error"].as_str());
    assert_eq!(0, failed["items"].as_array().unwrap().len());

    let hostile = "A <b>&\"剧";
    assert!(session
        .publish_results(seq, vec![result_item(hostile)], None)
        .await);
    let (_, _, snapshot) = results_json(&session).await;
    assert_eq!(Some("ready"), snapshot["state"].as_str());
    assert!(snapshot["error"].is_null());
    assert_eq!(Some(hostile), snapshot["items"][0]["title"].as_str());

    session.stop().await;
}

#[tokio::test]
async fn phone_play_posts_one_pick() {
    let session = start_phone_input("192.168.1.33").await.unwrap();
    let port = session.port();
    let token = session.token().to_string();
    let origin = session.origin().to_string();
    let play_url = format!("http://127.0.0.1:{port}/{token}/play");
    let client = reqwest::Client::new();
    let mut picks = session.subscribe_picks();

    let played = client
        .post(&play_url)
        .header("origin", origin.clone())
        .header("content-type", "application/json")
        .body(r#"{"series_id":"s1","title":"Alpha","first_episode_id":"s1-e1"}"#)
        .send()
        .await
        .expect("play");
    assert_eq!(200, played.status().as_u16());
    let answer: serde_json::Value = played.json().await.expect("play json");
    assert_eq!(serde_json::json!({ "ok": true }), answer);

    let pick = tokio::time::timeout(Duration::from_secs(2), picks.recv())
        .await
        .expect("pick broadcast")
        .expect("pick value");
    assert_eq!("s1", pick.series_id);
    assert_eq!("Alpha", pick.title);
    assert_eq!("s1-e1", pick.first_episode_id);
    assert!(picks.try_recv().is_err(), "exactly one pick per tap");

    // A urlencoded post is accepted too.
    let form = client
        .post(&play_url)
        .header("content-type", "application/x-www-form-urlencoded")
        .body("series_id=s2&title=Beta&first_episode_id=s2-e3")
        .send()
        .await
        .expect("form play");
    assert_eq!(200, form.status().as_u16());
    let second = tokio::time::timeout(Duration::from_secs(2), picks.recv())
        .await
        .expect("pick broadcast")
        .expect("pick value");
    assert_eq!("s2", second.series_id);

    for bad in [
        r#"{"title":"Alpha"}"#,
        r#"{"series_id":"bad id!","title":"Alpha"}"#,
        r#"{"series_id":"","title":"Alpha"}"#,
        r#"{"series_id":"s1","title":""}"#,
    ] {
        let rejected = client
            .post(&play_url)
            .header("content-type", "application/json")
            .body(bad)
            .send()
            .await
            .expect("invalid play");
        assert_eq!(400, rejected.status().as_u16(), "{bad}");
    }

    let foreign = client
        .post(&play_url)
        .header("origin", "http://evil.example")
        .header("content-type", "application/json")
        .body(r#"{"series_id":"s1","title":"Alpha"}"#)
        .send()
        .await
        .expect("foreign play");
    assert_eq!(403, foreign.status().as_u16());
    assert!(picks.try_recv().is_err(), "rejected picks never broadcast");

    session.stop().await;
}

#[tokio::test]
async fn phone_cover_rejects_a_non_allowlisted_url() {
    let session = start_phone_input("192.168.1.34").await.unwrap();
    let response = reqwest::Client::new()
        .get(format!(
            "http://127.0.0.1:{}/{}/cover?u=https%3A%2F%2F127.0.0.1%2Fa.jpg",
            session.port(),
            session.token()
        ))
        .send()
        .await
        .expect("cover");
    assert_eq!(400, response.status().as_u16());

    let wrong_token = reqwest::Client::new()
        .get(format!(
            "http://127.0.0.1:{}/not-the-token/cover?u=https%3A%2F%2Fp3-reading-sign.fqnovelpic.com%2Fa.jpg",
            session.port()
        ))
        .send()
        .await
        .expect("cover");
    assert_eq!(404, wrong_token.status().as_u16());

    session.stop().await;
}
