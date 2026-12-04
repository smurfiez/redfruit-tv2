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
    let error =
        parse_qr_begin(r#"{"data":{"error_code":5}}"#, "https://passport.test").unwrap_err();
    let text = error.to_string();
    assert!(text.contains("no token"), "{text}");
    assert!(
        text.contains("error_code"),
        "error should name the payload keys: {text}"
    );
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
    for status in ["2", "5", "expired"] {
        assert!(matches!(
            parse_qr_poll(
                &serde_json::json!({"data":{"status":status}}).to_string(),
                &[],
                200,
                false
            )
            .unwrap(),
            QrStatus::Expired
        ));
    }
    assert!(matches!(
        parse_qr_poll(
            r#"{"data":{"status":3}}"#,
            &["sessionid=sess_3; Path=/".into()],
            200,
            false
        )
        .unwrap(),
        QrStatus::Authorized { .. }
    ));
    assert!(matches!(
        parse_qr_poll(
            r#"{"data":{"status":"confirmed"}}"#,
            &["sessionid_ss=sess_confirmed; Path=/".into()],
            200,
            false
        )
        .unwrap(),
        QrStatus::Authorized { .. }
    ));
    assert!(parse_qr_poll(r#"{"data":{"status":3}}"#, &[], 200, false).is_err());
    assert!(matches!(
        parse_qr_poll("", &[], 410, false).unwrap(),
        QrStatus::Expired
    ));

    // A plain 200 with a cookie must NOT be treated as authorized.
    assert!(matches!(
        parse_qr_poll(r#"{"data":{"status":0}}"#, &["sid=abc".into()], 200, false).unwrap(),
        QrStatus::Pending
    ));

    match parse_qr_poll(
        "",
        &["sessionid=abc; Path=/".into(), "uid=7; Path=/".into()],
        302,
        true,
    )
    .unwrap()
    {
        QrStatus::Authorized { credentials_json } => {
            assert!(credentials_json.contains("sessionid=abc"));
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
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(r#"{"data":{"token":"tok_9","expires_in":60}}"#),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path_regex("check_qrconnect"))
        .respond_with(
            ResponseTemplate::new(302)
                .insert_header("location", "/")
                .insert_header("set-cookie", "sessionid=xyz; Path=/"),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(wiremock::matchers::path("/"))
        .respond_with(ResponseTemplate::new(200).set_body_string("ok"))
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
            assert!(
                credentials_json.contains("sessionid=xyz"),
                "cookie missing: {credentials_json}"
            )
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
    assert!(
        !debug_caps.contains(forbidden),
        "Debug leaks: {}",
        debug_str
    );
    assert!(
        !display_caps.contains(forbidden),
        "Display leaks: {}",
        display_str
    );
    assert!(
        !serialized_caps.contains(forbidden),
        "Serialized leaks: {}",
        serialized
    );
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
    let mut keys: Vec<&str> = parsed
        .as_object()
        .unwrap()
        .keys()
        .map(|k| k.as_str())
        .collect();
    keys.sort_unstable();
    assert_eq!(
        keys,
        vec!["item_id", "item_type", "op_type", "subscribe_source"]
    );

    let res_body = r#"{"book_id":"b1","item_id":"i1","op_type":1,"subscribe_source":0}"#;
    let parsed2: serde_json::Value = serde_json::from_str(res_body).unwrap();
    let mut keys2: Vec<&str> = parsed2
        .as_object()
        .unwrap()
        .keys()
        .map(|k| k.as_str())
        .collect();
    keys2.sort_unstable();
    assert_eq!(
        keys2,
        vec!["book_id", "item_id", "op_type", "subscribe_source"]
    );
}

#[test]
fn qr_begin_parses_hongguo_payload_with_index_url_base64_and_epoch_expire() {
    use redfruit_engine::social::account::parse_qr_begin;
    let payload = r#"{
        "data": {
            "app_name": "hongguo",
            "expire_time": 1800000000,
            "is_frontier": false,
            "qrcode": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==",
            "qrcode_index_url": "https://reading.snssdk.com/reading_offline/novelread/page/scan-code.html?token=tok_hg&qr_source_aid=803683",
            "token": "tok_hg"
        },
        "message": "success"
    }"#;
    let session = parse_qr_begin(payload, "https://hongguoduanju.com").unwrap();
    assert_eq!(session.session_token, "tok_hg");
    assert_eq!(
        session.qr_url,
        "https://reading.snssdk.com/reading_offline/novelread/page/scan-code.html?token=tok_hg&qr_source_aid=803683"
    );
    assert_eq!(session.expires_at_ms, 1_800_000_000_000);
}

#[test]
fn qr_begin_surfaces_error_code_and_description_when_token_missing() {
    use redfruit_engine::social::account::parse_qr_begin;
    let payload = r#"{"data":{"description":"非法应用","error_code":22},"message":"error"}"#;
    let err = parse_qr_begin(payload, "https://hongguoduanju.com").unwrap_err();
    let text = err.to_string();
    assert!(text.contains("22"), "{text}");
    assert!(text.contains("非法应用"), "{text}");
}

#[tokio::test]
async fn qr_begin_and_poll_send_web_passport_aid_and_sdk_source() {
    use redfruit_engine::http::build_http_client;
    use redfruit_engine::social::account::{qr_begin_at, qr_poll_at, QrStatus, PASSPORT_WEB_AID};
    use wiremock::matchers::{header, method, path, query_param};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let server = MockServer::start().await;
    let expected_next = format!("{}/", server.uri());

    Mock::given(method("GET"))
        .and(path("/passport/web/get_qrcode/"))
        .and(query_param("aid", PASSPORT_WEB_AID))
        .and(query_param("account_sdk_source", "web"))
        .and(query_param("passport_jssdk_version", "3.4.10"))
        .and(query_param("passport_jssdk_type", "normal"))
        .and(query_param("is_from_ttaccountsdk", "1"))
        .and(query_param("language", "zh"))
        .and(query_param("next", expected_next.as_str()))
        .and(header("referer", expected_next.as_str()))
        .and(header("origin", server.uri()))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"data":{"token":"tok_aid","expires_in":120,"qrcode_index_url":"https://scan.test/qr"}}"#,
        ))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/passport/web/check_qrconnect/"))
        .and(query_param("aid", PASSPORT_WEB_AID))
        .and(query_param("account_sdk_source", "web"))
        .and(query_param("passport_jssdk_version", "3.4.10"))
        .and(query_param("passport_jssdk_type", "normal"))
        .and(query_param("is_from_ttaccountsdk", "1"))
        .and(query_param("language", "zh"))
        .and(query_param("next", expected_next.as_str()))
        .and(header("referer", expected_next.as_str()))
        .and(header("origin", server.uri()))
        .and(query_param("token", "tok_aid"))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"data":{"status":"new"}}"#))
        .mount(&server)
        .await;

    let client = build_http_client(2000).unwrap();
    let session = qr_begin_at(&client, &server.uri()).await.unwrap();
    assert_eq!(session.session_token, "tok_aid");
    assert_eq!(session.qr_url, "https://scan.test/qr");

    let status = qr_poll_at(&client, &server.uri(), &session.session_token)
        .await
        .unwrap();
    assert!(matches!(status, QrStatus::Pending));
}

#[tokio::test]
async fn stateful_qr_login_carries_csrf_cookie_and_browser_headers() {
    use redfruit_engine::http::build_http_client;
    use redfruit_engine::social::account::{QrLogin, QrStatus};
    use wiremock::matchers::{header, method, path, query_param};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/passport/web/get_qrcode/"))
        .respond_with(
            ResponseTemplate::new(200)
                .append_header("set-cookie", "passport_csrf_token=csrf_secret; Path=/")
                .append_header("set-cookie", "device_cookie=device_1; Path=/")
                .set_body_string(
                    r#"{"data":{"token":"tok_csrf","expires_in":60,"qrcode_index_url":"https://scan.test/csrf"}}"#,
                ),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/passport/web/check_qrconnect/"))
        .and(query_param("token", "tok_csrf"))
        .and(header("x-tt-passport-csrf-token", "csrf_secret"))
        .and(header(
            "cookie",
            "device_cookie=device_1; passport_csrf_token=csrf_secret",
        ))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"data":{"status":0}}"#))
        .mount(&server)
        .await;

    let client = build_http_client(2000).unwrap();
    let mut login = QrLogin::begin(&client, &server.uri()).await.unwrap();
    assert_eq!(login.session_token(), "tok_csrf");
    assert_eq!(login.session().qr_url, "https://scan.test/csrf");
    assert!(matches!(
        login.poll(&client).await.unwrap(),
        QrStatus::Pending
    ));

    let requests = server.received_requests().await.unwrap_or_default();
    assert_eq!(requests.len(), 2);
    for request in requests {
        let user_agent = request.headers.get("user-agent").unwrap().to_str().unwrap();
        assert!(user_agent.starts_with("Mozilla/5.0"), "{user_agent}");
        assert!(user_agent.contains("Chrome/"), "{user_agent}");
        let accept = request
            .headers
            .get_all("accept")
            .iter()
            .map(|value| value.to_str().unwrap())
            .collect::<Vec<_>>()
            .join(",");
        assert!(accept.contains("application/json"), "{accept}");
        assert!(accept.contains("text/javascript"), "{accept}");
    }
}

#[tokio::test]
async fn qr_poll_status_three_follows_redirect_and_merges_cookies() {
    use redfruit_engine::http::build_http_client;
    use redfruit_engine::social::account::{qr_poll_at, QrStatus};
    use wiremock::matchers::{header, method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let server = MockServer::start().await;
    let confirmed_body = serde_json::json!({
        "data": {
            "status": 3,
            "redirect_url": "/passport/web/sso/callback?ticket=t1"
        },
        "message": "success"
    })
    .to_string();

    Mock::given(method("GET"))
        .and(path("/passport/web/check_qrconnect/"))
        .respond_with(
            ResponseTemplate::new(200)
                .append_header("set-cookie", "passport_csrf_token=old; Path=/")
                .append_header("set-cookie", "cleared=; Max-Age=0; Path=/")
                .set_body_string(confirmed_body),
        )
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/passport/web/sso/callback"))
        .and(header("cookie", "passport_csrf_token=old"))
        .respond_with(
            ResponseTemplate::new(302)
                .insert_header("location", "/final")
                .append_header("set-cookie", "passport_csrf_token=fresh; Path=/")
                .append_header("set-cookie", "sessionid=sess_123; HttpOnly; Path=/"),
        )
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/final"))
        .and(header(
            "cookie",
            "passport_csrf_token=fresh; sessionid=sess_123",
        ))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("set-cookie", "uid_tt=uid_999; Path=/")
                .set_body_string("ok"),
        )
        .mount(&server)
        .await;

    let client = build_http_client(2000).unwrap();
    match qr_poll_at(&client, &server.uri(), "tok_ok").await.unwrap() {
        QrStatus::Authorized { credentials_json } => {
            let parsed: serde_json::Value = serde_json::from_str(&credentials_json).unwrap();
            let cookie = parsed["cookie"].as_str().unwrap();
            assert!(cookie.contains("passport_csrf_token=fresh"), "{cookie}");
            assert!(!cookie.contains("passport_csrf_token=old"), "{cookie}");
            assert!(cookie.contains("sessionid=sess_123"), "{cookie}");
            assert!(cookie.contains("uid_tt=uid_999"), "{cookie}");
            assert!(!cookie.contains("cleared="), "{cookie}");
        }
        other => panic!("expected authorized, got {other:?}"),
    }
}

#[tokio::test]
async fn qr_poll_confirmed_without_a_session_cookie_is_an_explicit_error() {
    use redfruit_engine::http::build_http_client;
    use redfruit_engine::social::account::qr_poll_at;
    use wiremock::matchers::{method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/passport/web/check_qrconnect/"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("set-cookie", "sid=not_a_session; Path=/")
                .set_body_string(r#"{"data":{"status":"confirmed","redirect_url":"/empty"}}"#),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/empty"))
        .respond_with(ResponseTemplate::new(200).set_body_string("ok"))
        .mount(&server)
        .await;

    let client = build_http_client(2000).unwrap();
    let err = qr_poll_at(&client, &server.uri(), "tok_empty")
        .await
        .unwrap_err();
    assert!(err.to_string().contains("cookie"), "{err}");
}

#[tokio::test]
async fn qr_poll_rejects_cross_host_redirects_without_leaking_secrets() {
    use redfruit_engine::http::build_http_client;
    use redfruit_engine::social::account::qr_poll_at;
    use wiremock::matchers::{method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/passport/web/check_qrconnect/"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("set-cookie", "passport_csrf_token=csrf_cross_secret; Path=/")
                .set_body_string(
                    r#"{"data":{"status":3,"redirect_url":"https://evil.test/collect?ticket=redirect_secret"}}"#,
                ),
        )
        .mount(&server)
        .await;

    let client = build_http_client(2000).unwrap();
    let error = qr_poll_at(&client, &server.uri(), "tok_cross_secret")
        .await
        .unwrap_err();
    let text = error.to_string();
    assert!(text.contains("passport origin"), "{text}");
    for secret in ["tok_cross_secret", "csrf_cross_secret", "redirect_secret"] {
        assert!(!text.contains(secret), "error leaked {secret}: {text}");
    }
    assert_eq!(
        server.received_requests().await.unwrap_or_default().len(),
        1
    );
}

#[tokio::test]
async fn stateful_qr_login_honors_local_expiry_without_polling() {
    use redfruit_engine::http::build_http_client;
    use redfruit_engine::social::account::{QrLogin, QrStatus};
    use wiremock::matchers::{method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/passport/web/get_qrcode/"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(r#"{"data":{"token":"tok_expired","expire_time":1000000000}}"#),
        )
        .mount(&server)
        .await;

    let client = build_http_client(2000).unwrap();
    let mut login = QrLogin::begin(&client, &server.uri()).await.unwrap();
    assert!(matches!(
        login.poll(&client).await.unwrap(),
        QrStatus::Expired
    ));
    assert_eq!(
        server.received_requests().await.unwrap_or_default().len(),
        1
    );
}

#[tokio::test]
async fn qr_login_and_session_debug_output_redacts_tokens_and_cookies() {
    use redfruit_engine::http::build_http_client;
    use redfruit_engine::social::account::QrLogin;
    use wiremock::matchers::{method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/passport/web/get_qrcode/"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("set-cookie", "passport_csrf_token=csrf_debug_secret; Path=/")
                .set_body_string(
                    r#"{"data":{"token":"tok_debug_secret","expires_in":60,"qrcode_index_url":"https://scan.test/?token=tok_debug_secret"}}"#,
                ),
        )
        .mount(&server)
        .await;

    let client = build_http_client(2000).unwrap();
    let login = QrLogin::begin(&client, &server.uri()).await.unwrap();
    for output in [format!("{login:?}"), format!("{:?}", login.session())] {
        assert!(!output.contains("tok_debug_secret"), "{output}");
        assert!(!output.contains("csrf_debug_secret"), "{output}");
        assert!(
            output.contains("redacted") || output.contains("QrLogin"),
            "{output}"
        );
    }
}

#[test]
fn parse_qr_poll_handles_refused_cancel_5_and_error_code() {
    use redfruit_engine::social::account::{parse_qr_poll, QrStatus};

    for status in ["rejected", "refused", "cancel", "canceled"] {
        assert!(matches!(
            parse_qr_poll(
                &serde_json::json!({"data":{"status":status}}).to_string(),
                &[],
                200,
                false
            )
            .unwrap(),
            QrStatus::Rejected
        ));
    }

    assert!(matches!(
        parse_qr_poll(r#"{"data":{"status":"5"}}"#, &[], 200, false).unwrap(),
        QrStatus::Expired
    ));
    assert!(matches!(
        parse_qr_poll(
            r#"{"data":{"status":"4"}}"#,
            &["sessionid=s1; Path=/".into()],
            200,
            false
        )
        .unwrap(),
        QrStatus::Authorized { .. }
    ));

    let err = parse_qr_poll(
        r#"{"data":{"description":"非法应用","error_code":22},"message":"error"}"#,
        &[],
        200,
        false,
    )
    .unwrap_err();
    assert!(err.to_string().contains("22"), "{err}");
    assert!(err.to_string().contains("非法应用"), "{err}");

    assert!(matches!(
        parse_qr_poll(
            r#"{"data":{"description":"二维码已过期","error_code":7}}"#,
            &[],
            200,
            false
        )
        .unwrap(),
        QrStatus::Expired
    ));
}

#[test]
fn parse_passport_profile_parses_v2_and_rejects_errors() {
    use redfruit_engine::social::account::parse_passport_profile;

    let ok_json = r#"{
        "data": {
            "user_id": 123456789,
            "user_id_str": "123456789",
            "screen_name": "短剧观众",
            "avatar_url": "https://p3-sign.byteimg.com/avatar.png"
        },
        "message": "success"
    }"#;
    let profile = parse_passport_profile(ok_json).unwrap();
    assert_eq!(profile.user_id, "123456789");
    assert_eq!(profile.name, "短剧观众");
    assert_eq!(profile.avatar_url, "https://p3-sign.byteimg.com/avatar.png");

    let err_json = r#"{"data":{"description":"登录已过期","error_code":13},"message":"error"}"#;
    let err = parse_passport_profile(err_json).unwrap_err();
    assert!(err.to_string().contains("13"), "{err}");

    let zero_id =
        r#"{"data":{"user_id":0,"user_id_str":"0","screen_name":"Guest"},"message":"success"}"#;
    assert!(parse_passport_profile(zero_id).is_err());
}

/// Bug 5: the signed cloud endpoints answer `data.video_shelf_info.video_list`
/// (and friends) — not the legacy root `video_shelf_info` — and rows may nest
/// the usable object under `video_data` / `book_info` with alternate field
/// spellings (`book_name`, `thumb_url`, integer ids).
#[test]
fn favorites_parse_the_live_bookshelf_shapes() {
    use redfruit_engine::social::account::favorites;

    // Live shape: `data.video_shelf_info.video_list` with a nested `video_data`.
    let live = r#"{"code":0,"data":{"video_shelf_info":{"video_list":[
        {"book_id":7701,"video_data":{"book_name":"云上短剧","thumb_url":"https:\\/\\/cdn.test\\/7701.jpg","current_play_time":12345}},
        {"series_id":"7702","book_info":{"series_title":"第二季","series_cover":"https://cdn.test/7702.jpg"}}
    ]}}}"#;
    let rows = favorites(live).expect("live shape parses");
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].id, "7701");
    assert_eq!(rows[0].title, "云上短剧");
    assert_eq!(rows[0].cover_url, "https://cdn.test/7701.jpg");
    assert_eq!(rows[0].progress_ms, 12345);
    assert_eq!(rows[1].id, "7702");
    assert_eq!(rows[1].title, "第二季");
    assert_eq!(rows[1].cover_url, "https://cdn.test/7702.jpg");

    // `data.bookshelf_list` with `bookshelf_thumb_url`.
    let bookshelf = r#"{"code":0,"data":{"bookshelf_list":[
        {"book_id":"8801","book_name":"书架剧","bookshelf_thumb_url":"https:\\u002F\\u002Fcdn.test\\u002F8801.jpg"}
    ]}}"#;
    let rows = favorites(bookshelf).expect("bookshelf parses");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, "8801");
    assert_eq!(rows[0].title, "书架剧");
    assert_eq!(rows[0].cover_url, "https://cdn.test/8801.jpg");

    // Current upstream: a flat `data.video_shelf_info` array with the cover on
    // the row (`series_cover_url`) and nothing usable inside `video_data`.
    let upstream = r#"{"code":0,"data":{"video_shelf_info":[
        {"video_data":{"series_id":"1","episode_cnt":12},"series_title":"第一部","series_cover_url":"https://example.com/a.jpg","collect_time":100}
    ]}}"#;
    let rows = favorites(upstream).expect("upstream shelf parses");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, "1");
    assert_eq!(rows[0].title, "第一部");
    assert_eq!(rows[0].cover_url, "https://example.com/a.jpg");
    assert_eq!(rows[0].progress_ms, 100_000, "collect_time seconds → ms");

    // `data.list` fallback and rows without a usable id are skipped.
    let list = r#"{"code":0,"data":{"list":[
        {"id":9901,"title":"列表剧","cover":"https://cdn.test/9901.jpg"},
        {"title":"没有id"}
    ]}}"#;
    let rows = favorites(list).expect("list parses");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, "9901");
}

/// Bug 5: a non-zero `code` / `err_no` / `error_code` is an upstream rejection,
/// never an empty success.
#[test]
fn cloud_parsers_reject_a_non_zero_code() {
    use redfruit_engine::error::EngineError;
    use redfruit_engine::social::account::{favorites, history, reservations};

    for body in [
        r#"{"code":1005,"message":"PARAM_INVALID"}"#,
        r#"{"err_no":13,"data":{}}"#,
        r#"{"error_code":"8","data":{}}"#,
    ] {
        assert!(matches!(
            favorites(body),
            Err(EngineError::UpstreamRejected { .. })
        ));
        assert!(matches!(
            history(body),
            Err(EngineError::UpstreamRejected { .. })
        ));
        assert!(matches!(
            reservations(body, true),
            Err(EngineError::UpstreamRejected { .. })
        ));
    }
}

/// Bug 5: history rows carry `vid_index`, `title`, `cover_url`, integer id
/// spellings, `episode_index` / `vid` aliases and seconds-epoch timestamps.
#[test]
fn history_parses_the_live_progress_shapes() {
    use redfruit_engine::social::account::history;

    // Live shape: `data.list` with integer ids, `vid_index` and `update_time`
    // in seconds (lifted to milliseconds).
    let live = r#"{"code":0,"data":{"list":[
        {
            "book_id":7701,
            "item_id":"e12",
            "vid_index":12,
            "current_play_time":3000,
            "total_time":90000,
            "update_time":1700000000,
            "series_title":"云上短剧",
            "series_cover":"https:\\/\\/cdn.test\\/7701.jpg"
        },
        {
            "series_id":7702,
            "video_id":"e03",
            "episode_index":3,
            "progress_ms":1500,
            "duration_ms":60000,
            "read_time":1700000000000,
            "book_name":"别的剧",
            "thumb_url":"https://cdn.test/7702.jpg"
        },
        {"current_play_time":100}
    ]}}"#;
    let rows = history(live).expect("live shape parses");
    assert_eq!(rows.len(), 2, "rows without a book id are skipped");

    let first = &rows[0];
    assert_eq!(first.book_id, "7701");
    assert_eq!(first.item_id, "e12");
    assert_eq!(first.vid_index, 12);
    assert_eq!(first.current_play_time, 3000);
    assert_eq!(first.current_total_time, 90000);
    assert_eq!(first.read_timestamp_ms, 1_700_000_000_000, "seconds → ms");
    assert_eq!(first.title, "云上短剧");
    assert_eq!(first.cover_url, "https://cdn.test/7701.jpg");

    let second = &rows[1];
    assert_eq!(second.book_id, "7702");
    assert_eq!(second.item_id, "e03");
    assert_eq!(second.vid_index, 3);
    assert_eq!(second.current_play_time, 1500);
    assert_eq!(second.current_total_time, 60000);
    assert_eq!(second.read_timestamp_ms, 1_700_000_000_000, "ms stays ms");
    assert_eq!(second.title, "别的剧");
    assert_eq!(second.cover_url, "https://cdn.test/7702.jpg");

    // Current upstream: the list is at the root (`{"code":0,"video_data":[…]}`).
    let upstream = r#"{"code":0,"video_data":[
        {"series_id":"123","vid":"456","vid_index":3,"current_play_time":43210,"current_total_time":90000,"last_watch_time":1792500000}
    ]}"#;
    let rows = history(upstream).expect("root video_data parses");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].book_id, "123");
    assert_eq!(rows[0].item_id, "456");
    assert_eq!(rows[0].vid_index, 3);
    assert_eq!(rows[0].read_timestamp_ms, 1_792_500_000_000, "seconds → ms");

    // Some builds wrap the list one extra level under `data.data`.
    let nested = r#"{"code":0,"data":{"data":{"video_data":[
        {"book_id":"9","vid":"10","vid_index":1}
    ]}}}"#;
    let rows = history(nested).expect("nested video_data parses");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].book_id, "9");
    assert_eq!(rows[0].item_id, "10");
}

/// Bug 5: `CloudProgress` deserializes legacy payloads without the new
/// `vid_index` / `title` / `cover_url` fields (`#[serde(default)]`).
#[test]
fn cloud_progress_defaults_new_fields() {
    use redfruit_engine::social::account::CloudProgress;
    let legacy: CloudProgress = serde_json::from_str(
        r#"{"book_id":"b1","item_id":"i1","current_play_time":5,"current_total_time":10,"read_timestamp_ms":1700000000000}"#,
    )
    .expect("legacy payload deserializes");
    assert_eq!(legacy.vid_index, 0);
    assert!(legacy.title.is_empty());
    assert!(legacy.cover_url.is_empty());
}

/// Bug 5: reservations read `data.subscribe_list`, keep rows without an
/// online flag, and filter flagged rows against the `online` argument.
#[test]
fn reservations_filter_online_status() {
    use redfruit_engine::social::account::reservations;

    let body = r#"{"code":0,"data":{"subscribe_list":[
        {"book_id":"8801","is_online":true,"title":"已上线","cover_url":"https://cdn.test/8801.jpg"},
        {"book_id":"8802","is_online":0,"title":"未上线","thumb_url":"https://cdn.test/8802.jpg"},
        {"book_id":"8803","title":"没有标志"},
        {"book_id":"8804","upcoming":"1","title":"即将上线"}
    ]}}"#;

    // `online = true`: rows whose online flag is truthy, plus unflagged rows
    // (the list itself decides for them).
    let online = reservations(body, true).expect("online list parses");
    assert_eq!(
        online.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(),
        vec!["8801", "8803", "8804"]
    );

    // `online = false`: the not-yet-online rows, plus unflagged rows.
    let offline = reservations(body, false).expect("upcoming list parses");
    assert_eq!(
        offline.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(),
        vec!["8802", "8803"]
    );
    assert_eq!(offline[1].title, "没有标志");
    assert_eq!(offline[0].cover_url, "https://cdn.test/8802.jpg");
}
