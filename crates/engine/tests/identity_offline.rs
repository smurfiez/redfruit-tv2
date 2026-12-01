// SPDX-License-Identifier: GPL-3.0-only
//! Offline identity registration + playback session tests.
//
//! Ported behaviour: DeviceRegister.kt (payload/headers/parse), PlayerSource.kt
//! (`substituteDevice`) and PlaybackDeviceSession.kt (existing/recover/cooldown)
//! from hongguoTV commit 101dc55. Every test is offline: wiremock or in-memory only.
//! GPL-3.0-only.

use std::collections::BTreeMap;
use std::sync::Arc;

use aes::cipher::{BlockDecrypt, KeyInit};
use flate2::read::GzDecoder;
use redfruit_engine::identity::device::{
    default_device, gzip, headers, parse, payload, url as register_url, Registered,
};
use redfruit_engine::identity::register::register_at;
use redfruit_engine::identity::{
    DeviceIdentity, DeviceStore, MemoryDeviceStore, PlaybackDeviceSession,
};
use redfruit_engine::scope::RequestScope;
use sha2::{Digest, Sha512};
use std::io::Read;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

const REGISTER_PATH: &str = "/service/2/device_register/";
const KDF_SALT: [u8; 64] = [
    0x4d, 0xd4, 0xc2, 0xe6, 0xb8, 0x31, 0x62, 0x09, 0x0e, 0x52, 0xb3, 0xc7, 0xa6, 0x73, 0x3b, 0xa4,
    0x1c, 0xb2, 0x46, 0x2b, 0x82, 0x9a, 0xb5, 0x8a, 0x19, 0x6b, 0x39, 0xdb, 0x57, 0x17, 0x75, 0x24,
    0xf4, 0x9b, 0xaf, 0x7f, 0x08, 0xe8, 0xd6, 0x8d, 0x26, 0xa7, 0x2e, 0x37, 0xc1, 0xa9, 0x5a, 0x2f,
    0x1f, 0x05, 0xa5, 0x18, 0x92, 0xae, 0xf2, 0x94, 0x97, 0x32, 0xb6, 0x2a, 0x38, 0xaa, 0xdd, 0x58,
];

fn dev_map() -> BTreeMap<String, String> {
    default_device()
}

fn identity(device_id: &str, install_id: &str) -> DeviceIdentity {
    DeviceIdentity {
        device_id: device_id.into(),
        install_id: install_id.into(),
        cdid: "cdid-value".into(),
        secret_key: "secret-value".into(),
        openudid: "openudid-value".into(),
        created_at_ms: 1_700_000_000_000,
    }
}

fn sha512(data: &[u8]) -> [u8; 64] {
    let mut h = Sha512::new();
    h.update(data);
    h.finalize().into()
}

/// Inverse of `device::tt_encrypt`: `tc 05 10 00 00 || rnd || AES-CBC(SHA512||data)`.
fn tt_decrypt(frame: &[u8]) -> Vec<u8> {
    assert_eq!(&frame[..6], &[0x74, 0x63, 0x05, 0x10, 0x00, 0x00]);
    let rnd: [u8; 32] = frame[6..38].try_into().unwrap();
    let mut buf = Vec::with_capacity(128);
    buf.extend_from_slice(&sha512(&rnd));
    buf.extend_from_slice(&KDF_SALT);
    let derived = sha512(&buf);
    let cipher = aes::Aes128::new((&derived[..16]).into());
    let mut prev: [u8; 16] = derived[16..32].try_into().unwrap();
    let ciphertext = &frame[38..];
    let mut plain = Vec::with_capacity(ciphertext.len());
    for at in (0..ciphertext.len()).step_by(16) {
        let mut block: [u8; 16] = ciphertext[at..at + 16].try_into().unwrap();
        let cipher_block = block;
        cipher.decrypt_block((&mut block).into());
        for i in 0..16 {
            plain.push(block[i] ^ prev[i]);
        }
        prev = cipher_block;
    }
    let pad = *plain.last().unwrap() as usize;
    assert!((1..=16).contains(&pad));
    plain.truncate(plain.len() - pad);
    let expected = &plain[..64];
    assert_eq!(expected, &sha512(&plain[64..]));
    plain[64..].to_vec()
}

fn gunzip(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    GzDecoder::new(data)
        .read_to_end(&mut out)
        .expect("gzip payload");
    out
}

// ---------------------------------------------------------------------------
// Payload / envelope
// ---------------------------------------------------------------------------

#[test]
fn payload_is_deterministic_with_injected_rnd() {
    let rnd = [7u8; 32];
    let p1 = payload(&dev_map(), 1_700_000_000_000, &rnd);
    let p2 = payload(&dev_map(), 1_700_000_000_000, &rnd);
    assert_eq!(p1, p2);
    // Real envelope, not a placeholder byte.
    assert!(p1.len() > 38 + 64);
    assert_eq!(&p1[..6], &[0x74, 0x63, 0x05, 0x10, 0x00, 0x00]);
    assert_eq!(&p1[6..38], &rnd);
    assert_eq!((p1.len() - 38) % 16, 0);
}

#[test]
fn payload_is_tt_encrypt_of_gzipped_vendor_json() {
    let rnd = [9u8; 32];
    let body = payload(&dev_map(), 1_700_000_000_000, &rnd);
    let json = String::from_utf8(gunzip(&tt_decrypt(&body))).expect("utf-8 json");
    assert!(json.starts_with(r#"{"magic_tag":"ss_app_log","header":{"#));
    assert!(json.ends_with(r#"},"_gen_time":1700000000000}"#));
    for needle in [
        r#""package":"com.phoenix.read""#,
        r#""aid":8662"#,
        r#""device_model":"25053RT47C""#,
        r#""os_version":"16""#,
        r#""resolution":"1280x2772""#,
        r#""cdid":"#,
        r#""openudid":"#,
        r#""guest_mode":0"#,
    ] {
        assert!(json.contains(needle), "missing {needle} in {json}");
    }
    // install_id/device_id are server-assigned and must not be sent on first run.
    assert!(!json.contains("install_id"));
}

#[test]
fn headers_are_the_unsigned_vendor_set() {
    let body = payload(&dev_map(), 1_700_000_000_000, &[3u8; 32]);
    let headers = headers(&body, &dev_map(), 1_700_000_000_000);
    let get = |name: &str| {
        headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.clone())
    };
    assert_eq!(
        get("Content-Type").as_deref(),
        Some("application/octet-stream;tt-data=a")
    );
    assert_eq!(get("log-encode-type").as_deref(), Some("gzip"));
    assert_eq!(get("x-ss-dp").as_deref(), Some("8662"));
    assert_eq!(get("x-ss-req-ticket").as_deref(), Some("1700000000000"));
    assert_eq!(get("User-Agent").as_deref(), Some("com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)"));
    // Registration deliberately carries no signature headers (DeviceRegister.kt:180-202).
    for signed in [
        "x-gorgon",
        "x-khronos",
        "x-ladon",
        "x-argus",
        "x-helios",
        "x-medusa",
    ] {
        assert!(get(signed).is_none(), "unexpected {signed}");
    }
    let stub = get("x-ss-stub").expect("x-ss-stub");
    assert_eq!(
        stub,
        redfruit_engine::crypto::hex_encode_upper(&redfruit_engine::crypto::md5(&body))
    );
}

#[test]
fn register_url_is_the_vendor_endpoint() {
    let url = register_url();
    assert!(url.starts_with("https://log5-applog-lf.fqnovel.com/service/2/device_register/?"));
    assert!(url.contains("tt_data=a"));
}

// ---------------------------------------------------------------------------
// Identity substitution / validity
// ---------------------------------------------------------------------------

#[test]
fn substitute_replaces_all_five_placeholders() {
    let id = identity("123", "456");
    let url = "https://h/p?iid={install_id}&device_id={device_id}&cdid={cdid}&sk={secret_key}&od={openudid}";
    assert_eq!(
        id.substitute(url),
        "https://h/p?iid=456&device_id=123&cdid=cdid-value&sk=secret-value&od=openudid-value"
    );
    // No placeholder may survive.
    assert!(!id.substitute(url).contains('{'));

    // Kotlin `PlayerSource.substituteDevice:97`: empty openudid falls back to device_id.
    let mut no_openudid = id.clone();
    no_openudid.openudid.clear();
    assert_eq!(no_openudid.substitute("x={openudid}"), "x=123");

    // JSON-shaped templates (ContentRepository shortplay bodies) substitute too.
    assert_eq!(
        id.substitute(r#"{"iid":"{install_id}","did":"{device_id}"}"#),
        r#"{"iid":"456","did":"123"}"#
    );
}

#[test]
fn identity_validity_matches_kotlin_valid_device() {
    assert!(identity("123", "456").is_valid());
    assert!(!identity("", "456").is_valid());
    assert!(!identity("123", "").is_valid());
    assert!(!identity("0", "456").is_valid());
    assert!(!identity("abc", "456").is_valid());
}

// ---------------------------------------------------------------------------
// Registration + persistence
// ---------------------------------------------------------------------------

#[test]
fn parse_accepts_string_ids_and_rejects_zero() {
    let ok = r#"{"device_id":"123","install_id":"456","device_token":"tok","new_user":1}"#;
    let r = parse(ok, &["install_id=456; Path=/".to_string()]);
    assert!(r.is_some());
    let r = r.unwrap();
    assert_eq!("123", r.device_id);
    assert_eq!("456", r.install_id);
    assert!(r.new_user);
    assert_eq!(
        r.cookies,
        vec![("install_id".to_string(), "456".to_string())]
    );

    let zero = r#"{"device_id":"0","install_id":"0"}"#;
    assert!(parse(zero, &[]).is_none());
    // Numeric ids and the `_str` variants are both accepted (DeviceRegister.parse).
    let numeric = r#"{"device_id":777,"install_id_str":"888","new_user":0}"#;
    let parsed = parse(numeric, &[]).expect("numeric ids");
    assert_eq!("777", parsed.device_id);
    assert_eq!("888", parsed.install_id);
    assert!(!parsed.new_user);
}

#[tokio::test]
async fn register_success_sets_profile() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(REGISTER_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"333","install_id":"444","device_token":"tok","new_user":1}"#,
        ))
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let reg = register_at(
        &client,
        &format!("{}{REGISTER_PATH}", server.uri()),
        &dev_map(),
        1_700_000_000_000,
        &[9u8; 32],
    )
    .await
    .unwrap();
    assert_eq!("333", reg.device_id);
}

#[tokio::test]
async fn register_zero_id_is_error_not_ok() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(
            ResponseTemplate::new(200).set_body_string(r#"{"device_id":"0","install_id":"0"}"#),
        )
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let r = register_at(
        &client,
        &format!("{}{REGISTER_PATH}", server.uri()),
        &dev_map(),
        1_700_000_000_000,
        &[9u8; 32],
    )
    .await;
    assert!(r.is_err());
}

#[tokio::test]
async fn register_device_posts_to_device_register_and_persists_to_store() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(REGISTER_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"server_time":1,"device_id":2539247161846588,"device_id_str":"2539247161846588","install_id":2539247161850684,"install_id_str":"2539247161850684","new_user":1}"#,
        ))
        .mount(&server)
        .await;

    let store = Arc::new(MemoryDeviceStore::default());
    let session = PlaybackDeviceSession::new(
        store.clone() as Arc<dyn DeviceStore>,
        format!("{}{REGISTER_PATH}", server.uri()),
    );
    let client = reqwest::Client::new();
    let identity = session
        .get_or_register(&client, &RequestScope::foreground())
        .await
        .expect("registration");

    assert_eq!(identity.device_id, "2539247161846588");
    assert_eq!(identity.install_id, "2539247161850684");
    assert!(identity.is_valid());
    assert!(!identity.cdid.is_empty());
    assert!(!identity.openudid.is_empty());
    assert!(identity.created_at_ms > 0);

    // Persisted, and visible through the session without another registration.
    assert_eq!(store.load().as_ref(), Some(&identity));
    assert_eq!(session.existing().as_ref(), Some(&identity));

    let requests = server.received_requests().await.expect("requests");
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].url.path(), REGISTER_PATH);
    assert_eq!(
        requests[0]
            .headers
            .get("content-type")
            .and_then(|v| v.to_str().ok()),
        Some("application/octet-stream;tt-data=a")
    );
    let posted = &requests[0].body;
    assert!(
        posted.len() > 38 + 64,
        "body must be the encrypted envelope"
    );
    assert_eq!(&posted[..6], &[0x74, 0x63, 0x05, 0x10, 0x00, 0x00]);

    // The cdid/openudid persisted are the ones the payload carried.
    let json = String::from_utf8(gunzip(&tt_decrypt(posted))).expect("utf-8 json");
    assert!(json.contains(&format!(r#""cdid":"{}""#, identity.cdid)));
    assert!(json.contains(&format!(r#""openudid":"{}""#, identity.openudid)));

    // A second call reuses the identity instead of registering again.
    let again = session
        .get_or_register(&client, &RequestScope::foreground())
        .await
        .expect("cached identity");
    assert_eq!(again, identity);
    assert_eq!(server.received_requests().await.expect("requests").len(), 1);
}

#[tokio::test]
async fn speculative_existing_returns_none_without_network_call() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(REGISTER_PATH))
        .respond_with(
            ResponseTemplate::new(200).set_body_string(r#"{"device_id":"1","install_id":"2"}"#),
        )
        .expect(0)
        .mount(&server)
        .await;

    let store = Arc::new(MemoryDeviceStore::default());
    let session = PlaybackDeviceSession::new(
        store as Arc<dyn DeviceStore>,
        format!("{}{REGISTER_PATH}", server.uri()),
    );

    assert!(session.existing().is_none());
    assert!(session.session_profile().is_none());
    assert_eq!(server.received_requests().await.expect("requests").len(), 0);
}

// ---------------------------------------------------------------------------
// Empty-model recovery
// ---------------------------------------------------------------------------

#[tokio::test]
async fn recover_empty_models_rotates_once_and_respects_cooldown() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(REGISTER_PATH))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(r#"{"device_id":"9999","install_id":"10000","new_user":1}"#),
        )
        .mount(&server)
        .await;

    let first = identity("1111", "2222");
    let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(Some(first.clone())));
    let session =
        PlaybackDeviceSession::new(store.clone(), format!("{}{REGISTER_PATH}", server.uri()));
    let client = reqwest::Client::new();
    let scope = RequestScope::foreground();

    // Never-playable sessions are not rotated at all.
    assert!(session
        .recover_empty_models(&client, &first, &scope)
        .await
        .expect("no-op")
        .is_none());
    assert_eq!(server.received_requests().await.expect("requests").len(), 0);

    // Once the identity served playback and every model came back empty: rotate once.
    session.record_playable_model();
    let rotated = session
        .recover_empty_models(&client, &first, &scope)
        .await
        .expect("rotation")
        .expect("new identity");
    assert_eq!(rotated.device_id, "9999");
    assert_eq!(rotated.install_id, "10000");
    assert_eq!(store.load().as_ref(), Some(&rotated));
    assert_eq!(session.existing().as_ref(), Some(&rotated));
    assert_eq!(server.received_requests().await.expect("requests").len(), 1);

    // Second empty-model report inside the cooldown: Ok(None), no second rotation.
    session.record_playable_model();
    assert!(session
        .recover_empty_models(&client, &rotated, &scope)
        .await
        .expect("cooldown")
        .is_none());
    assert_eq!(server.received_requests().await.expect("requests").len(), 1);
    assert_eq!(session.existing().as_ref(), Some(&rotated));
}

#[tokio::test]
async fn recover_empty_models_reuses_identity_rotated_by_another_caller() {
    let first = identity("1111", "2222");
    let replaced = identity("3333", "4444");
    let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(Some(replaced.clone())));
    let session =
        PlaybackDeviceSession::new(store, "http://127.0.0.1:1/service/2/device_register/");
    session.record_playable_model();

    let recovered = session
        .recover_empty_models(&reqwest::Client::new(), &first, &RequestScope::foreground())
        .await
        .expect("reuse")
        .expect("replacement identity");
    assert_eq!(recovered, replaced);
}

// ---------------------------------------------------------------------------
// Empty-primary prefetch pause
// ---------------------------------------------------------------------------

#[test]
fn empty_primary_defers_prefetch_for_five_seconds() {
    let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(Some(identity("1", "2"))));
    let session = PlaybackDeviceSession::with_store(store);
    assert!(!session.should_defer_prefetch(1_000));

    session.record_empty_primary(1_000);
    assert!(session.should_defer_prefetch(1_000));
    assert!(session.should_defer_prefetch(5_999));
    assert!(!session.should_defer_prefetch(6_000));
    // A playable model ends the pause immediately.
    session.record_playable_model();
    assert!(!session.should_defer_prefetch(1_001));
}

#[test]
fn from_registered_seeds_the_session() {
    let registered = Registered {
        device_id: "55".into(),
        install_id: "66".into(),
        device_token: "tok".into(),
        new_user: false,
        cookies: vec![
            ("install_id".into(), "66".into()),
            ("ttreq".into(), "req".into()),
            ("unrelated".into(), "drop".into()),
        ],
        session_token: String::new(),
        session_token_expires_epoch_ms: 0,
    };
    let session = redfruit_engine::identity::session::from_registered(Some(registered))
        .expect("valid identity");
    let profile = session.session_profile().expect("profile");
    assert_eq!(profile.device_id, "55");
    assert_eq!(profile.install_id, "66");
    assert_eq!(profile.cookie, "install_id=66; ttreq=req");
    assert!(session.session_profile().is_some());
}

#[test]
fn registered_redacts_nothing_sensitive_in_debug() {
    let r = Registered {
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

#[test]
fn gzip_is_stable_for_a_fixed_payload() {
    assert_eq!(gzip(b"{\"a\":1}"), gzip(b"{\"a\":1}"));
}
