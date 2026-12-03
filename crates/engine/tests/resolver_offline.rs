// SPDX-License-Identifier: GPL-3.0-only
//! Offline playback resolver tests (wiremock only; nothing leaves the machine).
//!
//! Port of the resolution order in `ContentRepository.streamLadderWithCompatibility`
//! (ContentRepository.kt:982-1069) and `MobilePlayback.kt` from hongguoTV commit
//! 101dc55. GPL-3.0-only.

use std::io::Read;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

use flate2::read::GzDecoder;
use redfruit_engine::crypto::b64_encode;
use redfruit_engine::identity::{
    DeviceIdentity, DeviceStore, MemoryDeviceStore, PlaybackDeviceSession,
};
use redfruit_engine::playback::endpoint::Endpoints;
use redfruit_engine::playback::{DeviceCodecProfile, PlaybackResolver, StreamLadder};
use redfruit_engine::scope::RequestScope;
use serde_json::Value;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

const REGISTER_PATH: &str = "/service/2/device_register/";
/// The resolver's V5 single-episode primary POST (7.4.7.32 current-App).
const V5_SINGLE_PATH: &str = "/novel/player/video_model/v1/";
/// The legacy V5 `player` POST (SDK 7.4.3.32), the primary's fallback.
const PRIMARY_PATH: &str = "/novel/player/multi_video_model/player/v1";
/// The single-episode VOD model POST (`legacy_single`).
const SINGLE_PATH: &str = "/novel/player/video_model/v1";
/// The legacy `preload` scene, kept as the alternate-host fallback.
const PRELOAD_PATH: &str = "/novel/player/multi_video_model/preload/v1";
const VIDEO_TAB_PATH: &str = "/reading/bookapi/video_tab/multi_video_model/v1/";
const VIDEO_ID: &str = "1001";

// ------------------------------------------------------------------- fixtures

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

fn session(existing: Option<DeviceIdentity>, server: &MockServer) -> PlaybackDeviceSession {
    let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(existing));
    PlaybackDeviceSession::new(store, format!("{}{REGISTER_PATH}", server.uri()))
}

fn hevc_device() -> DeviceCodecProfile {
    DeviceCodecProfile {
        supports_hevc: true,
        max_height: 1080,
    }
}

/// A successful current-App ladder body for `id`.
fn preload_model(id: &str) -> String {
    format!(
        r#"{{"code":0,"data":{{"1004":{{"{id}":{{"video_model":{{"video_list":[
        {{"codec_type":"h264","quality_desc":"1080P","vwidth":1080,"vheight":1920,"main_url":"https://cdn.test/{id}-1080.mp4"}},
        {{"codec_type":"h264","quality_desc":"480P","vwidth":480,"vheight":854,"main_url":"https://cdn.test/{id}-480.mp4"}}
        ]}}}}}}}}}}"#
    )
}

/// A successful batch preload body carrying a model for every `ids`
/// (`data["1004"]` keyed per requested episode — the live-verified layout).
fn preload_batch_model(ids: &[&str]) -> String {
    let mut models = serde_json::Map::new();
    for id in ids {
        models.insert(
            (*id).to_string(),
            serde_json::json!({
                "video_model": {"video_list": [
                    {"codec_type":"h264","quality_desc":"1080P","vwidth":1080,"vheight":1920,
                     "main_url": format!("https://cdn.test/{id}-1080.mp4")},
                    {"codec_type":"h264","quality_desc":"480P","vwidth":480,"vheight":854,
                     "main_url": format!("https://cdn.test/{id}-480.mp4")}
                ]}
            }),
        );
    }
    serde_json::json!({"code": 0, "data": {"1004": models}}).to_string()
}

/// A successful `video_tab` body for `id`.
fn tab_model(id: &str) -> String {
    format!(
        r#"{{"code":0,"data":{{"video_model_data":{{"{id}":{{"video_model":{{"video_list":[
        {{"codec_type":"h264","quality_desc":"720P","vwidth":720,"vheight":1280,"main_url":"https://cdn.test/{id}-720.mp4"}}
        ]}}}}}}}}}}"#
    )
}

/// A usable single-episode model object (flat `data.video_model` payload).
fn single_video_model(id: &str) -> Value {
    serde_json::json!({
        "video_list": [
            {"codec_type":"h264","quality_desc":"1080P","vwidth":1080,"vheight":1920,
             "main_url": format!("https://cdn.test/{id}-1080.mp4")}
        ]
    })
}

/// A single-episode answer whose `data.video_model` carries `encoded`
/// (object, JSON string or base64 JSON — `single_model` accepts all three).
fn flat_answer(encoded: Value) -> String {
    serde_json::json!({"code": 0, "data": {"video_model": encoded}}).to_string()
}

/// Resolves against one primary mock answering empty (the batch preload
/// primary, unmounted fallbacks) and one `V5_SINGLE_PATH` mock answering
/// `body` — the demoted single-episode route under test.
async fn resolve_primary(body: String) -> (StreamLadder, MockServer) {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(body))
        .mount(&server)
        .await;
    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect("ladder");
    (ladder, server)
}

fn gunzip(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    GzDecoder::new(data)
        .read_to_end(&mut out)
        .expect("gzip body");
    out
}

fn header<'a>(request: &'a Request, name: &str) -> Option<&'a str> {
    request
        .headers
        .get(name)
        .and_then(|value| value.to_str().ok())
}

fn query_param(request: &Request, key: &str) -> Option<String> {
    request
        .url
        .query_pairs()
        .find(|(name, _)| name == key)
        .map(|(_, value)| value.into_owned())
}

/// Responds with `body` only after `empty` empty-200 answers.
struct AfterEmpty {
    calls: AtomicUsize,
    empty: usize,
    body: String,
}

impl Respond for AfterEmpty {
    fn respond(&self, _request: &Request) -> ResponseTemplate {
        let seen = self.calls.fetch_add(1, Ordering::SeqCst);
        if seen < self.empty {
            ResponseTemplate::new(200).set_body_string("")
        } else {
            ResponseTemplate::new(200).set_body_string(self.body.clone())
        }
    }
}

async fn requests(server: &MockServer) -> Vec<Request> {
    server.received_requests().await.expect("recorded requests")
}

// ------------------------------------------------ 1b. demoted V5 single route

#[tokio::test]
async fn v5_single_model_resolves_ladder_with_medusa_and_helios_headers() {
    let server = MockServer::start().await;
    // The primary batch preload answers empty; the demoted single-episode
    // route carries the usable model.
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model(VIDEO_ID)))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect("ladder");

    assert_eq!("v5_single", ladder.route_used);
    assert_eq!(VIDEO_ID, ladder.video_id);
    assert_eq!(2, ladder.renditions.len());
    assert_eq!(1080, ladder.renditions[0].quality);
    assert_eq!("https://cdn.test/1001-1080.mp4", ladder.renditions[0].url);

    let recorded = requests(&server).await;
    assert_eq!(2, recorded.len(), "empty preload primary, then the v5 single");
    let request = &recorded[1];
    assert_eq!("POST", request.method.as_str());
    assert_eq!(V5_SINGLE_PATH, request.url.path());
    // The V5 mobile signature keeps only the Medusa/Helios/Khronos trio.
    assert!(header(request, "x-medusa").is_some(), "missing x-medusa");
    assert!(header(request, "x-helios").is_some(), "missing x-helios");
    assert!(header(request, "x-khronos").is_some(), "missing x-khronos");
    // Playback never carries account cookies.
    assert!(header(request, "cookie").is_none());
    assert_eq!(Some("gzip"), header(request, "content-encoding"));
    assert_eq!(
        Some("application/json; charset=utf-8"),
        header(request, "content-type")
    );
    // The current-App contract sends the platform `http.agent` UA, not Cronet.
    let ua = header(request, "user-agent").expect("user-agent");
    assert!(ua.contains("Dalvik"), "ua={ua}");
    // The 7.4.7.32 current-App query advertises the new build.
    assert_eq!(
        Some("74732".to_string()),
        query_param(request, "version_code")
    );
    assert_eq!(
        Some("7.4.7.32".to_string()),
        query_param(request, "version_name")
    );
    // `x-ss-stub` is the MD5 of the (gzip) body the request carries.
    let expected =
        redfruit_engine::crypto::hex_encode_upper(&redfruit_engine::crypto::md5(&request.body));
    assert_eq!(Some(expected.as_str()), header(request, "x-ss-stub"));

    // The flat single-episode payload, exactly the 7.4.7.32 field list.
    let body: Value = serde_json::from_slice(&gunzip(&request.body)).expect("gzip JSON body");
    assert_eq!(serde_json::json!(VIDEO_ID), body["video_id"]);
    assert_eq!(0, body["video_id_type"]);
    assert_eq!(4, body["device_level"]);
    assert_eq!(true, body["need_all_video_definition"]);
    assert_eq!(false, body["need_mp4_align"]);
    assert_eq!(false, body["use_os_player"]);
    assert_eq!(1024, body["video_platform"]);
    assert_eq!(4, body["source"]);
    assert_eq!("", body["from_video_id"]);
    // The signed query names the registered identity, never the static default.
    assert_eq!(Some("2222".to_string()), query_param(request, "iid"));
    assert_eq!(Some("1111".to_string()), query_param(request, "device_id"));
}

/// The official 7.4.7.32 client fetches models through the batch preload
/// route (captured 2026-12-04, `docs/plan/10-TIER1-CAPTURE-JOURNAL.md` §22):
/// it is the primary attempt, and its body matches the capture field-for-field.
#[tokio::test]
async fn preload_batch_is_primary_with_official_payload() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model(VIDEO_ID)))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect("preload ladder");

    assert_eq!("v5_preload", ladder.route_used);

    let recorded = requests(&server).await;
    assert_eq!(
        1,
        recorded.len(),
        "preload is the primary attempt: no fallback requests"
    );
    let request = &recorded[0];
    assert_eq!(PRELOAD_PATH, request.url.path());
    let body: Value = serde_json::from_slice(&gunzip(&request.body)).expect("gzip JSON body");
    assert_eq!(2, body["biz_param"]["device_level"]);
    assert_eq!(true, body["biz_param"]["use_server_dns"]);
    assert_eq!("cold_start_stage", body["biz_param"]["use_server_dns_scene"]);
    assert_eq!(false, body["biz_param"]["disable_digg_stat"]);
    assert_eq!(false, body["biz_param"]["disable_video_relate_book"]);
    assert_eq!(true, body["biz_param"]["need_all_video_definition"]);
    assert_eq!(false, body["biz_param"]["need_mp4_align"]);
    assert_eq!(false, body["biz_param"]["use_os_player"]);
    assert_eq!(1024, body["biz_param"]["video_platform"]);
    assert_eq!(0, body["biz_param"]["detail_page_version"]);
    assert_eq!("preload", body["dr_scene"]);
    assert_eq!(
        serde_json::json!({ "1004": [serde_json::json!(VIDEO_ID)] }),
        body["mixed_video_id_map"]
    );
    // The V5 mobile signature keeps only the Medusa/Helios/Khronos trio.
    assert!(header(request, "x-medusa").is_some(), "missing x-medusa");
    assert!(header(request, "x-helios").is_some(), "missing x-helios");
    assert!(header(request, "x-khronos").is_some(), "missing x-khronos");
    // Playback never carries account cookies.
    assert!(header(request, "cookie").is_none());
    assert_eq!(Some("gzip"), header(request, "content-encoding"));
    assert_eq!(
        Some("application/json; charset=utf-8"),
        header(request, "content-type")
    );
    // The current-App contract sends the platform `http.agent` UA, not Cronet.
    let ua = header(request, "user-agent").expect("user-agent");
    assert!(ua.contains("Dalvik"), "ua={ua}");
    // The 7.4.7.32 current-App query advertises the new build.
    assert_eq!(
        Some("74732".to_string()),
        query_param(request, "version_code")
    );
    assert_eq!(
        Some("7.4.7.32".to_string()),
        query_param(request, "version_name")
    );
    // `x-ss-stub` is the MD5 of the (gzip) body the request carries.
    let expected =
        redfruit_engine::crypto::hex_encode_upper(&redfruit_engine::crypto::md5(&request.body));
    assert_eq!(Some(expected.as_str()), header(request, "x-ss-stub"));
    // The signed query names the registered identity, never the static default.
    assert_eq!(Some("2222".to_string()), query_param(request, "iid"));
    assert_eq!(Some("1111".to_string()), query_param(request, "device_id"));
}

// ------------------------------------------ batch preload (opportunistic prewarm)

/// One signed batch-preload POST must resolve every requested episode: the
/// wire accepts a tier → list-of-ids map, so a prewarm wave costs one model
/// request instead of one per episode.
#[tokio::test]
async fn batch_preload_resolves_every_requested_episode_from_one_request() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_batch_model(&[
            "1001", "1002", "1003",
        ])))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let identity = playback.existing().expect("registered identity");
    // One id is duplicated to prove the dedupe keeps the wire payload unique.
    let ids = [
        "1001".to_string(),
        "1002".to_string(),
        "1003".to_string(),
        "1002".to_string(),
    ];
    let map = resolver
        .resolve_batch(
            &RequestScope::foreground(),
            &ids,
            &identity,
            hevc_device(),
            1080,
        )
        .await
        .expect("batch ladders");

    assert_eq!(map.len(), 3, "one entry per unique id");
    for id in ["1001", "1002", "1003"] {
        let ladder = map
            .get(id)
            .expect("every requested id is keyed")
            .as_ref()
            .expect("the batch answered this episode");
        assert_eq!(id, ladder.video_id);
        assert_eq!("v5_preload", ladder.route_used);
        assert_eq!(2, ladder.renditions.len());
        assert_eq!(1080, ladder.renditions[0].quality);
        assert_eq!(
            format!("https://cdn.test/{id}-1080.mp4"),
            ladder.renditions[0].url
        );
    }

    let recorded = requests(&server).await;
    assert_eq!(
        1,
        recorded.len(),
        "one batch POST covers every requested episode"
    );
    let request = &recorded[0];
    assert_eq!(PRELOAD_PATH, request.url.path());
    let body: Value = serde_json::from_slice(&gunzip(&request.body)).expect("gzip JSON body");
    let tier = body["mixed_video_id_map"]["1004"].as_array().expect("tier");
    assert_eq!(3, tier.len(), "duplicates are deduped on the wire");
    for id in ["1001", "1002", "1003"] {
        assert!(
            tier.contains(&serde_json::json!(id)),
            "tier missing {id}: {tier:?}"
        );
    }
    assert_eq!("preload", body["dr_scene"]);
}

/// An empty 200 for a prewarm wave is not an error: every id simply maps to
/// `None` and the caller decides whether to warm another way.
#[tokio::test]
async fn batch_preload_empty_vendor_body_maps_every_id_to_none() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let identity = playback.existing().expect("registered identity");
    let ids = ["1001".to_string(), "1002".to_string()];
    let map = resolver
        .resolve_batch(
            &RequestScope::foreground(),
            &ids,
            &identity,
            hevc_device(),
            1080,
        )
        .await
        .expect("an empty body is not a batch error");

    assert_eq!(2, map.len());
    assert!(map.values().all(Option::is_none));
    assert_eq!(1, requests(&server).await.len());
}

// ------------------------------------------ 1c. legacy V5 player fallback

#[tokio::test]
async fn empty_preload_and_v5_single_fall_back_to_legacy_player() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model(VIDEO_ID)))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect("player fallback ladder");

    assert_eq!("v5_player", ladder.route_used);
    assert_eq!(2, ladder.renditions.len());

    let recorded = requests(&server).await;
    assert_eq!(
        3,
        recorded.len(),
        "preload primary POST, v5 single POST, then player POST"
    );
    assert_eq!(PRELOAD_PATH, recorded[0].url.path());
    assert_eq!(V5_SINGLE_PATH, recorded[1].url.path());
    assert_eq!(PRIMARY_PATH, recorded[2].url.path());
    // The fallback keeps the 7.4.3.32 `player` contract.
    assert_eq!(
        Some("74332".to_string()),
        query_param(&recorded[2], "version_code")
    );
    let ua = header(&recorded[2], "user-agent").expect("user-agent");
    assert!(ua.contains("Cronet"), "ua={ua}");
}

// --------------------------- 1c. `data.video_model` response shapes ---------
//
// The 7.4.7.32 endpoint answers `data.video_model` as an object or a JSON
// string, and `single_model` also unwraps base64 JSON.

#[tokio::test]
async fn v5_single_route_accepts_video_model_as_object() {
    let (ladder, server) = resolve_primary(flat_answer(single_video_model(VIDEO_ID))).await;
    assert_eq!("v5_single", ladder.route_used);
    assert_eq!(1, ladder.renditions.len());
    assert_eq!("https://cdn.test/1001-1080.mp4", ladder.renditions[0].url);
    let recorded = server.received_requests().await.expect("recorded");
    let on_v5_single = recorded
        .iter()
        .filter(|request| request.url.path() == V5_SINGLE_PATH)
        .count();
    assert_eq!(
        1, on_v5_single,
        "the demoted v5 single POST runs once after the empty preload primary"
    );
}

#[tokio::test]
async fn v5_single_route_accepts_video_model_as_json_string() {
    let encoded = Value::String(single_video_model(VIDEO_ID).to_string());
    let (ladder, _server) = resolve_primary(flat_answer(encoded)).await;
    assert_eq!("v5_single", ladder.route_used);
    assert_eq!("https://cdn.test/1001-1080.mp4", ladder.renditions[0].url);
}

#[tokio::test]
async fn v5_single_route_accepts_video_model_as_base64_json() {
    let encoded = Value::String(b64_encode(single_video_model(VIDEO_ID).to_string().as_bytes()));
    let (ladder, _server) = resolve_primary(flat_answer(encoded)).await;
    assert_eq!("v5_single", ladder.route_used);
    assert_eq!("https://cdn.test/1001-1080.mp4", ladder.renditions[0].url);
}

// ------------------------- 1d. alt-host 7.4.7.32 sweep (ROUTE_V5_ALT_SINGLE)

#[tokio::test]
async fn alt_host_serves_v5_single_model_under_alt_single_route() {
    let base = MockServer::start().await;
    // Every route on the primary base answers with a body but no usable
    // rendition (a batch for a different episode), so the resolver reaches the
    // bounded alternate-host sweep.
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&base)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model("999")))
        .mount(&base)
        .await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&base)
        .await;
    Mock::given(method("POST"))
        .and(path(SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&base)
        .await;
    Mock::given(method("GET"))
        .and(path(VIDEO_TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&base)
        .await;

    // The alternate host only speaks the 7.4.7.32 single-episode contract.
    let alt = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model(VIDEO_ID)))
        .mount(&alt)
        .await;

    let playback = session(Some(identity("1111", "2222")), &base);
    let http = reqwest::Client::new();
    let resolver = PlaybackResolver::with_endpoints(
        &playback,
        &http,
        Endpoints {
            ladder_base: base.uri(),
            video_tab_base: base.uri(),
            alt_hosts: vec![alt.uri()],
        },
    );
    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect("alt-host ladder");

    // On the alternate hosts the v5-single answer reports under its own label.
    assert_eq!("v5_alt_single", ladder.route_used);
    assert_eq!(2, ladder.renditions.len());

    // The alt request keeps the full 7.4.7.32 single-episode contract.
    let recorded = alt.received_requests().await.expect("recorded requests");
    assert_eq!(1, recorded.len(), "only the v5 single POST on the alt host");
    assert_eq!(V5_SINGLE_PATH, recorded[0].url.path());
    assert_eq!(
        Some("74732".to_string()),
        query_param(&recorded[0], "version_code")
    );
    assert!(header(&recorded[0], "x-medusa").is_some());
    assert_eq!(Some("gzip"), header(&recorded[0], "content-encoding"));
}

// ------------------------------------------- 2. video_tab GET fallback (Issue #83)

#[tokio::test]
async fn empty_200_on_v5_single_falls_back_to_v5_video_tab_get_without_stub() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(VIDEO_TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(tab_model(VIDEO_ID)))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            720,
            false,
        )
        .await
        .expect("video_tab ladder");

    assert_eq!("v5_video_tab", ladder.route_used);
    assert_eq!(1, ladder.renditions.len());
    assert_eq!(720, ladder.renditions[0].quality);

    let recorded = requests(&server).await;
    // preload primary POST -> v5 single POST -> player fallback POST ->
    // single-episode model POST (unmounted here, 404) -> tab GET
    assert_eq!(5, recorded.len());
    let tab = recorded
        .iter()
        .find(|request| request.method.as_str() == "GET")
        .expect("video_tab GET");
    assert_eq!(VIDEO_TAB_PATH, tab.url.path());
    assert_eq!(Some(VIDEO_ID.to_string()), query_param(tab, "video_id"));
    // Empty bytes are signing input only: no stub, no body headers, no cookies.
    assert!(
        header(tab, "x-ss-stub").is_none(),
        "GET must not carry x-ss-stub"
    );
    assert!(
        header(tab, "content-type").is_none(),
        "GET must not carry Content-Type"
    );
    assert!(
        header(tab, "content-encoding").is_none(),
        "GET must not carry Content-Encoding"
    );
    assert!(header(tab, "cookie").is_none());
    assert!(tab.body.is_empty(), "video_tab GET has no body");
    assert!(header(tab, "x-medusa").is_some());
    assert!(header(tab, "x-helios").is_some());
}

// ------------------------------------------- 3. single bounded identity recovery

#[tokio::test]
async fn all_empty_200_triggers_single_identity_recovery_then_succeeds() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(AfterEmpty {
            calls: AtomicUsize::new(0),
            empty: 1,
            body: preload_model(VIDEO_ID),
        })
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(VIDEO_TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(REGISTER_PATH))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(r#"{"device_id":"9999","install_id":"10000","new_user":1}"#),
        )
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    // Only a session that once served playback is rotated.
    playback.record_playable_model();
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect("recovered ladder");

    assert_eq!("v5_preload", ladder.route_used);
    assert_eq!(
        "9999",
        playback.existing().expect("rotated identity").device_id
    );

    let recorded = requests(&server).await;
    let posts: Vec<&Request> = recorded
        .iter()
        .filter(|request| request.url.path() == PRELOAD_PATH)
        .collect();
    let tabs = recorded
        .iter()
        .filter(|request| request.url.path() == VIDEO_TAB_PATH)
        .count();
    let registrations = recorded
        .iter()
        .filter(|request| request.url.path() == REGISTER_PATH)
        .count();
    // The full ladder once, then exactly one retry of the primary route.
    assert_eq!(2, posts.len(), "one retry after recovery");
    assert_eq!(1, tabs);
    assert_eq!(1, registrations, "exactly one rotation");
    // The retry signs with the replacement identity.
    assert_eq!(Some("10000".to_string()), query_param(posts[1], "iid"));
    assert_eq!(Some("9999".to_string()), query_param(posts[1], "device_id"));
}

// ------------------------------------------------ 4. business rejection is final

#[tokio::test]
async fn rejection_code_10001_stops_immediately_without_fallback() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"code":10001,"data":{}}"#))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let error = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect_err("business rejection must surface");

    assert_eq!(Some(10001), error.upstream_code());
    assert_eq!(1, requests(&server).await.len(), "no fallback, no rotation");
}

// ---------------------------------------------------------- 5. 429 is final

#[tokio::test]
async fn rate_limit_429_stops_immediately_with_retry_after() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(429).insert_header("retry-after", "7"))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let error = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect_err("429 must surface");

    match error {
        redfruit_engine::error::EngineError::RateLimited { retry_after_secs } => {
            assert_eq!(Some(7), retry_after_secs);
        }
        other => panic!("expected RateLimited, got {other:?}"),
    }
    assert_eq!(1, requests(&server).await.len(), "no retry on 429");
}

// ------------------------------------------------------- 6. strict episode pick

#[tokio::test]
async fn wrong_episode_id_in_batch_response_is_rejected() {
    let server = MockServer::start().await;
    // All V5 routes answer with a batch for a *different* episode.
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model("999")))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model("999")))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model("999")))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(VIDEO_TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(tab_model("999")))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let error = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect_err("another episode's model must never be played");

    assert!(
        matches!(error, redfruit_engine::error::EngineError::NoPlayableSource),
        "got {error:?}"
    );
    assert!(
        !format!("{error:?}").contains("999-1080"),
        "no other episode's rendition may leak into the error"
    );
}

// ------------------------------------------------------- 7. speculative safety

#[tokio::test]
async fn speculative_prefetch_never_triggers_fallback_or_registration() {
    // (a) Without an identity a prefetch fails before any network call.
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model(VIDEO_ID)))
        .mount(&server)
        .await;
    let playback = session(None, &server);
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let error = resolver
        .resolve(
            &RequestScope::speculative(),
            VIDEO_ID,
            hevc_device(),
            1080,
            true,
        )
        .await
        .expect_err("speculative without an identity must fail");
    assert!(matches!(
        error,
        redfruit_engine::error::EngineError::AuthRequired
    ));
    assert!(
        requests(&server).await.is_empty(),
        "no registration, no probe"
    );

    // (b) An empty primary is returned as-is: no video_tab GET, no rotation.
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    let playback = session(Some(identity("1111", "2222")), &server);
    playback.record_playable_model();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let error = resolver
        .resolve(
            &RequestScope::speculative(),
            VIDEO_ID,
            hevc_device(),
            1080,
            true,
        )
        .await
        .expect_err("empty primary stays empty for a prefetch");
    assert!(matches!(
        error,
        redfruit_engine::error::EngineError::EmptyResponse
    ));
    let recorded = requests(&server).await;
    assert_eq!(
        1,
        recorded.len(),
        "speculative prefetch touches one endpoint"
    );
    assert_eq!(PRELOAD_PATH, recorded[0].url.path());
    assert_eq!("1111", playback.existing().expect("identity").device_id);
}

// -------------------------- 8. legacy preload alt-host fallback
#[tokio::test]
async fn empty_primary_and_tab_falls_back_to_preload_alt_host() {
    let server = MockServer::start().await;
    // The primary (batch preload), the v5 single and the player fallback
    // return a non-empty body without a usable rendition (wrong episode), and
    // video_tab answers empty, so the resolver still checks the alternate
    // host's legacy `preload` POST.
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model("999")))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model("999")))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model("999")))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(VIDEO_TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;

    // The alternate host only speaks the legacy `preload` contract.
    let alt = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model(VIDEO_ID)))
        .mount(&alt)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let resolver = PlaybackResolver::with_endpoints(
        &playback,
        &http,
        Endpoints {
            ladder_base: server.uri(),
            video_tab_base: server.uri(),
            alt_hosts: vec![alt.uri()],
        },
    );
    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect("alt-host ladder");

    assert_eq!("v5_alt_host", ladder.route_used);
    assert_eq!(2, ladder.renditions.len());
    assert_eq!("https://cdn.test/1001-1080.mp4", ladder.renditions[0].url);
}

#[tokio::test]
async fn all_empty_primary_single_and_tab_stops_before_alt_hosts() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(VIDEO_TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    let http = reqwest::Client::new();
    let uri = server.uri();
    let resolver = PlaybackResolver::with_endpoints(
        &playback,
        &http,
        Endpoints {
            ladder_base: uri.clone(),
            video_tab_base: uri.clone(),
            alt_hosts: vec![uri],
        },
    );
    let error = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect_err("all-empty must stop before alt_hosts");

    assert!(
        matches!(error, redfruit_engine::error::EngineError::EmptyResponse),
        "got {error:?}"
    );
    let recorded = requests(&server).await;
    assert_eq!(
        5, recorded.len(),
        "preload + v5_single + player + single + video_tab only"
    );
    assert_eq!(
        1,
        recorded
            .iter()
            .filter(|req| req.url.path() == PRELOAD_PATH)
            .count(),
        "only the primary preload; no alt-host sweep when !saw_body"
    );
    assert!(playback.models_backed_off());
}

#[tokio::test]
async fn post_rotation_recovery_retry_only_hits_primary() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(V5_SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(PRIMARY_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(SINGLE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(VIDEO_TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(REGISTER_PATH))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(r#"{"device_id":"9999","install_id":"10000","new_user":1}"#),
        )
        .mount(&server)
        .await;

    let playback = session(Some(identity("1111", "2222")), &server);
    playback.record_playable_model();
    let http = reqwest::Client::new();
    let uri = server.uri();
    let resolver = PlaybackResolver::with_endpoints(
        &playback,
        &http,
        Endpoints {
            ladder_base: uri.clone(),
            video_tab_base: uri.clone(),
            alt_hosts: vec![uri],
        },
    );
    let error = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect_err("empty primary after rotation must stop without fallback");

    assert!(
        matches!(error, redfruit_engine::error::EngineError::EmptyResponse),
        "got {error:?}"
    );
    let recorded = requests(&server).await;
    let count = |p: &str| recorded.iter().filter(|r| r.url.path() == p).count();
    assert_eq!(1, count(V5_SINGLE_PATH), "v5 single runs only before rotation");
    assert_eq!(1, count(PRIMARY_PATH), "player runs only before rotation");
    assert_eq!(1, count(SINGLE_PATH), "single runs only before rotation");
    assert_eq!(1, count(VIDEO_TAB_PATH), "video_tab runs only before rotation");
    assert_eq!(1, count(REGISTER_PATH), "one rotation");
    assert_eq!(
        2, count(PRELOAD_PATH),
        "primary before rotation + retry after rotation, no alt-host sweep"
    );
    assert!(playback.models_backed_off());
}

#[tokio::test]
async fn adaptive_backoff_escalates_and_clears_on_playable_model() {
    let server = MockServer::start().await;
    let playback = session(Some(identity("1111", "2222")), &server);

    assert!(!playback.models_backed_off());
    assert_eq!(0, playback.models_backoff_remaining_ms());

    // First all-empty failure -> 15 s backoff.
    playback.note_all_models_empty();
    assert!(playback.models_backed_off());
    let first_ms = playback.models_backoff_remaining_ms();
    assert!(
        (10_000..=15_000).contains(&first_ms),
        "expected ~15s initial backoff, got {first_ms}ms"
    );

    // Consecutive all-empty failure -> escalates to 60 s backoff.
    playback.note_all_models_empty();
    let second_ms = playback.models_backoff_remaining_ms();
    assert!(
        (50_000..=60_000).contains(&second_ms),
        "expected ~60s escalated backoff, got {second_ms}ms"
    );

    // Backed-off resolve must fail immediately without touching the network.
    Mock::given(method("POST"))
        .and(path(PRELOAD_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(preload_model(VIDEO_ID)))
        .mount(&server)
        .await;
    let http = reqwest::Client::new();
    let resolver =
        PlaybackResolver::with_endpoints(&playback, &http, Endpoints::pinned(&server.uri()));
    let err = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect_err("backed-off resolve must short-circuit");
    assert!(matches!(err, redfruit_engine::error::EngineError::EmptyResponse));
    assert!(requests(&server).await.is_empty());

    // Playable model clears backoff and resets the escalation counter.
    playback.record_playable_model();
    assert!(!playback.models_backed_off());
    assert_eq!(0, playback.models_backoff_remaining_ms());

    let ladder = resolver
        .resolve(
            &RequestScope::foreground(),
            VIDEO_ID,
            hevc_device(),
            1080,
            false,
        )
        .await
        .expect("resolve succeeds once backoff cleared");
    assert_eq!("v5_preload", ladder.route_used);

    // Next failure starts back at the initial 15 s backoff, not 60 s.
    playback.note_all_models_empty();
    let reset_ms = playback.models_backoff_remaining_ms();
    assert!(
        (10_000..=15_000).contains(&reset_ms),
        "expected reset to ~15s backoff, got {reset_ms}ms"
    );
}
