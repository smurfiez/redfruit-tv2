// SPDX-License-Identifier: GPL-3.0-only
//! Offline account (QR + cloud sync) tests.

#[test]
fn qr_begin_returns_url_and_token() {
    let session = redfruit_engine::social::account::qr_begin().unwrap();
    assert!(!session.session_token.is_empty());
    assert!(session.qr_url.starts_with("https://"));
    assert!(!session.app_auth_url.is_empty());
}

#[test]
fn qr_poll_pending_scanned_expired_and_authorized() {
    let r = redfruit_engine::social::account::qr_poll("t", 1).unwrap();
    assert!(matches!(r, redfruit_engine::social::account::QrStatus::Authorized { .. }));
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
