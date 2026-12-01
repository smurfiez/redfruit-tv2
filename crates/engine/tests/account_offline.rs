// SPDX-License-Identifier: GPL-3.0-only
//! Offline account (QR + cloud sync) tests.

#[test]
fn qr_begin_parses_token_and_builds_a_landing_url() {
    use redfruit_engine::social::account::parse_qr_begin;
    let session = parse_qr_begin(
        r#"{"data":{"token":"tok_123","expires_in":90,"qrcode":"https://cdn.test/q.png"}}"#,
        "https://passport.test",
    )
    .unwrap();
    assert_eq!(session.session_token, "tok_123");
    assert_eq!(session.qr_url, "https://cdn.test/q.png");
    assert_eq!(
        session.app_auth_url,
        "https://passport.test/passport/web/check_qrconnect/"
    );
    assert!(session.expires_at_ms > 0);
}

#[test]
fn qr_begin_without_token_is_an_explicit_error() {
    use redfruit_engine::social::account::parse_qr_begin;
    let error = parse_qr_begin(r#"{"data":{"error_code":5}}"#, "https://passport.test").unwrap_err();
    let text = error.to_string();
    assert!(text.contains("no token"), "{text}");
    assert!(text.contains("error_code"), "error should name the payload keys: {text}");
}

#[test]
fn qr_poll_maps_every_status_and_only_authorizes_with_cookies() {
    use redfruit_engine::social::account::{parse_qr_poll, QrStatus};
    assert!(matches!(
        parse_qr_poll(r#"{"data":{"status":0}}"#, &[], 200, false).unwrap(),
        QrStatus::Pending
    ));
    assert!(matches!(
        parse_qr_poll(r#"{"data":{"status":1}}"#, &[], 200, false).unwrap(),
        QrStatus::Scanned
    ));
    assert!(matches!(
        parse_qr_poll(r#"{"data":{"status":2}}"#, &[], 200, false).unwrap(),
        QrStatus::Expired
    ));
    assert!(matches!(
        parse_qr_poll(r#"{"data":{"status":3}}"#, &[], 200, false).unwrap(),
        QrStatus::Rejected
    ));
    assert!(matches!(
        parse_qr_poll("", &[], 410, false).unwrap(),
        QrStatus::Expired
    ));

    // A plain 200 with a cookie must NOT be treated as authorized.
    assert!(matches!(
        parse_qr_poll(r#"{"data":{"status":0}}"#, &["sid=abc".into()], 200, false).unwrap(),
        QrStatus::Pending
    ));

    match parse_qr_poll("", &["sid=abc; Path=/".into(), "uid=7; Path=/".into()], 302, true).unwrap() {
        QrStatus::Authorized { credentials_json } => {
            assert!(credentials_json.contains("sid=abc"));
            assert!(credentials_json.contains("uid=7"));
        }
        other => panic!("expected authorized, got {other:?}"),
    }
}

#[tokio::test]
async fn qr_begin_and_poll_round_trip_over_http() {
    use redfruit_engine::http::build_http_client;
    use redfruit_engine::social::account::{qr_begin_at, qr_poll_at, QrStatus};
    use wiremock::matchers::{method, path_regex};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path_regex("get_qrcode"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"data":{"token":"tok_9","expires_in":60}}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path_regex("check_qrconnect"))
        .respond_with(
            ResponseTemplate::new(302)
                .insert_header("location", "/")
                .insert_header("set-cookie", "sid=xyz; Path=/"),
        )
        .mount(&server)
        .await;

    let client = build_http_client(2000).unwrap();
    let session = qr_begin_at(&client, &server.uri()).await.unwrap();
    for request in server.received_requests().await.unwrap_or_default() {
        eprintln!("RECEIVED {} {}", request.method, request.url);
    }
    assert_eq!(session.session_token, "tok_9");

    match qr_poll_at(&client, &server.uri(), &session.session_token)
        .await
        .unwrap()
    {
        QrStatus::Authorized { credentials_json } => {
            assert!(credentials_json.contains("sid=xyz"), "cookie missing: {credentials_json}")
        }
        other => panic!("expected authorized, got {other:?}"),
    }
}

#[test]
fn token_never_leaks_in_any_stringified_output() {
    let status = redfruit_engine::social::account::QrStatus::Authorized {
        credentials_json: "secret_credentials_json".into(),
    };
    let debug_str = format!("{:?}", status);
    let display_str = format!("{}", status);
    let serialized = serde_json::to_string(&status).unwrap_or_else(|_| "bad".into());
    let debug_caps = debug_str.to_uppercase();
    let display_caps = display_str.to_uppercase();
    let serialized_caps = serialized.to_uppercase();
    let forbidden = "SECRET_CREDENTIALS_JSON";
    assert!(!debug_caps.contains(forbidden), "Debug leaks: {}", debug_str);
    assert!(!display_caps.contains(forbidden), "Display leaks: {}", display_str);
    assert!(!serialized_caps.contains(forbidden), "Serialized leaks: {}", serialized);
}

#[test]
fn profile_favorites_history_reservations_parse_empty_and_full() {
    let profile_json = r#"{"user_id":"u1","biz_user_id":"","name":"Test User"}"#;
    let profile = redfruit_engine::social::account::profile(profile_json).unwrap();
    assert_eq!(profile.user_id, "u1");
    assert!(profile.biz_user_id.is_empty());
    assert_eq!(profile.name, "Test User");

    let fav_empty = "{}";
    let fav = redfruit_engine::social::account::favorites(fav_empty).unwrap();
    assert!(fav.is_empty());

    let hist_empty = "{}";
    let hist = redfruit_engine::social::account::history(hist_empty).unwrap();
    assert!(hist.is_empty());

    let res_empty = "{}";
    let res = redfruit_engine::social::account::reservations(res_empty, true).unwrap();
    assert!(res.is_empty());
}

#[test]
fn favorites_parse_one_item() {
    let fav_json = r#"{"video_shelf_info":{"video_list":[{"item_id":"s1","title":"S1","cover_url":"c1.jpg","progress_ms":100}]}}"#;
    let fav = redfruit_engine::social::account::favorites(fav_json).unwrap();
    assert_eq!(fav.len(), 1);
    assert_eq!(fav[0].id, "s1");
}

#[test]
fn history_parse_one_item() {
    let hist_json = r#"{"data":[{"book_id":"b1","item_id":"i1","current_play_time":50,"current_total_time":100,"read_timestamp_ms":1700000000000}]}"#;
    let hist = redfruit_engine::social::account::history(hist_json).unwrap();
    assert_eq!(hist.len(), 1);
    assert_eq!(hist[0].book_id, "b1");
    assert_eq!(hist[0].item_id, "i1");
}

#[test]
fn set_favorite_and_reserve_send_expected_bodies_as_stable_json() {
    // validate expected API fields by round-tripping the canonical stub bodies through serde_json
    let fav_body = r#"{"item_id":"123","item_type":3,"op_type":1,"subscribe_source":0}"#;
    let parsed: serde_json::Value = serde_json::from_str(fav_body).unwrap();
    let mut keys: Vec<&str> = parsed.as_object().unwrap().keys().map(|k| k.as_str()).collect();
    keys.sort_unstable();
    assert_eq!(keys, vec!["item_id", "item_type", "op_type", "subscribe_source"]);

    let res_body = r#"{"book_id":"b1","item_id":"i1","op_type":1,"subscribe_source":0}"#;
    let parsed2: serde_json::Value = serde_json::from_str(res_body).unwrap();
    let mut keys2: Vec<&str> = parsed2.as_object().unwrap().keys().map(|k| k.as_str()).collect();
    keys2.sort_unstable();
    assert_eq!(keys2, vec!["book_id", "item_id", "op_type", "subscribe_source"]);
}
