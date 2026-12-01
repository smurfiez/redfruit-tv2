// SPDX-License-Identifier: GPL-3.0-only
// Task 6 verification: LAN phone-input server (offline, loopback only).

use redfruit_engine::local_srv::phone_input::{
    start_phone_input, validate_lan_ipv4, MAX_QUERY_CHARS, SSDP_DESCRIPTION, TOKEN_CHARS,
};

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
    let mut queries = session.subscribe();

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
    assert_eq!("不霸的女孩", delivered, "query is trimmed before broadcast");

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
    assert_eq!("dark comedy", second);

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
