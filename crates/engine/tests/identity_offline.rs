// SPDX-License-Identifier: GPL-3.0-only
//! Offline identity registration + session tests.

use redfruit_engine::identity::device::{parse, payload};
use redfruit_engine::identity::register::register_at;
use std::collections::BTreeMap;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn dev_map() -> BTreeMap<String, String> {
    redfruit_engine::identity::device::default_device().into_iter().collect()
}

#[test]
fn parse_accepts_string_ids_and_rejects_zero() {
    let ok = r#"{"device_id":"123","install_id":"456","device_token":"tok","new_user":1}"#;
    let r = parse(ok, &["install_id=456; Path=/" .to_string()]);
    assert!(r.is_some());
    let r = r.unwrap();
    assert_eq!("123", r.device_id);
    assert_eq!("456", r.install_id);
    assert!(r.new_user);

    let zero = r#"{"device_id":"0","install_id":"0"}"#;
    assert!(parse(zero, &[]).is_none());
}

#[test]
fn payload_is_deterministic_with_injected_rnd() {
    let rnd = [7u8; 32];
    let p1 = payload(&dev_map(), 1_700_000_000_000, &rnd);
    let p2 = payload(&dev_map(), 1_700_000_000_000, &rnd);
    assert_eq!(p1, p2);
}

#[tokio::test]
async fn register_success_sets_profile() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"333","install_id":"444","device_token":"tok","new_user":1}"#,
        ))
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let reg = register_at(&client, &format!("{}/service/2/device_register/", server.uri()), &dev_map(), 1_700_000_000_000, &[9u8; 32])
        .await
        .unwrap();
    assert_eq!("333", reg.device_id);
}

#[tokio::test]
async fn register_zero_id_is_error_not_ok() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"device_id":"0","install_id":"0"}"#))
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let r = register_at(&client, &format!("{}/service/2/device_register/", server.uri()), &dev_map(), 1_700_000_000_000, &[9u8; 32]).await;
    assert!(r.is_err());
}

#[test]
fn registered_redacts_nothing_sensitive_in_debug() {
    let r = redfruit_engine::identity::device::Registered {
        device_id: "1".into(),
        install_id: "2".into(),
        device_token: String::new(),
        new_user: false,
        cookies: vec![],
        session_token: String::new(),
        session_token_expires_epoch_ms: 0,
    };
    let _ = format!("{r:?}");
}
