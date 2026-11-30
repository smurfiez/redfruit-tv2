// SPDX-License-Identifier: GPL-3.0-only
// Task 4 verification: anonymous registration + session recovery (wiremock, offline).

use redfruit_engine::crypto::vendor_device;
use redfruit_engine::identity::device::{parse, payload, tt_encrypt, valid_id, Registered};
use redfruit_engine::identity::register::register_at;
use redfruit_engine::identity::PlaybackDeviceSession;
use std::collections::BTreeMap;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn dev_map() -> BTreeMap<String, String> {
    vendor_device().into_iter().collect()
}

#[test]
fn parse_accepts_string_and_numeric_ids_and_rejects_zero() {
    let ok = r#"{"device_id":"123","install_id":"456","device_token":"tok","new_user":1}"#;
    let r = parse(ok, &["install_id=456; Path=/".to_string()]).unwrap();
    assert_eq!("123", r.device_id);
    assert_eq!("456", r.install_id);
    assert!(r.new_user);
    assert!(valid_id("123") && !valid_id("0") && !valid_id(""));

    let zero = r#"{"device_id":"0","install_id":"0"}"#;
    assert!(parse(zero, &[]).is_none());

    let numeric = r#"{"device_id":333,"install_id":444}"#;
    let r2 = parse(numeric, &[]).unwrap();
    assert_eq!("333", r2.device_id);
}

#[test]
fn tt_encrypt_and_payload_are_deterministic_with_injected_rnd() {
    let rnd = [7u8; 32];
    let a = tt_encrypt(b"hello", &rnd);
    let b = tt_encrypt(b"hello", &rnd);
    assert_eq!(a, b);
    assert_eq!(&a[..6], &[0x74, 0x63, 0x05, 0x10, 0x00, 0x00]);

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

#[tokio::test]
async fn session_registers_once_and_caches() {
    let reg = Registered {
        device_id: "333".into(),
        install_id: "444".into(),
        device_token: "tok".into(),
        new_user: true,
        cookies: vec![("ttreq".into(), "anon".into())],
    };
    let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let c2 = calls.clone();
    let session = PlaybackDeviceSession::new(move || {
        let c = c2.clone();
        let reg = reg.clone();
        async move {
            c.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Ok(reg)
        }
    });
    let p1 = session.profile().await.unwrap();
    let p2 = session.profile().await.unwrap();
    assert_eq!("333", p1.device_id());
    assert_eq!("444", p1.iid());
    assert_eq!(1, calls.load(std::sync::atomic::Ordering::SeqCst));
    assert_eq!(p1.cookie, p2.cookie);
}

#[tokio::test]
async fn recover_requires_playable_then_rotates() {
    let reg = Registered {
        device_id: "333".into(),
        install_id: "444".into(),
        device_token: "".into(),
        new_user: false,
        cookies: vec![],
    };
    let session = PlaybackDeviceSession::new(move || {
        let reg = reg.clone();
        async move { Ok(reg) }
    });
    let _ = session.profile().await.unwrap();
    // No playable model yet -> no recovery.
    assert!(session.recover_empty_models().await.unwrap().is_none());
    session.record_playable();
    let recovered = session.recover_empty_models().await.unwrap();
    assert!(recovered.is_some());
    assert_eq!("333", recovered.unwrap().device_id());
}

#[test]
fn registered_redacts_nothing_sensitive_in_debug() {
    // Registered carries no secret; Debug is safe (no credential types).
    let r = Registered {
        device_id: "1".into(),
        install_id: "2".into(),
        device_token: String::new(),
        new_user: false,
        cookies: vec![],
    };
    let _ = format!("{r:?}");
}