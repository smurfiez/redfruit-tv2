// SPDX-License-Identifier: GPL-3.0-only
//! Offline coverage for the surfaces the adapter serves from loopback:
//! image proxy + cache, decrypted stream proxy, LAN phone input, cloud sync and
//! device re-registration. Every upstream is a local `wiremock`.

use redfruit_engine::local_srv::image_proxy::ImageCache;
use redfruit_ffi::api;
use redfruit_ffi::dto::{CloudProgressDto, DiagnosticsDto};
use wiremock::matchers::{header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

static SEAM: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// These tests share one process-global engine plus upstream environment
/// variables, so they must not run concurrently.
async fn seam() -> tokio::sync::MutexGuard<'static, ()> {
    SEAM.lock().await
}

fn temp_cache(tag: &str) -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!(
        "redfruit-ffi-{tag}-{}-{:?}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    std::fs::create_dir_all(&dir).expect("temp cache dir");
    dir
}

async fn init_cache(dir: &std::path::Path) {
    api::init(dir.to_string_lossy().to_string(), None)
        .await
        .expect("init");
}

/// A cover URL the image proxy's SSRF allowlist accepts.
const ALLOWED_COVER: &str = "https://p3-sign.byteimg.com/cover.png";

/// Seed the on-disk image cache exactly like a previous fetch would have, so the
/// proxy can be exercised without any upstream host.
async fn seed_cover(cache_dir: &std::path::Path, bytes: &[u8], content_type: &str) {
    let dir = cache_dir.join("img_cache");
    std::fs::create_dir_all(&dir).expect("img_cache dir");
    let key = ImageCache::key(ALLOWED_COVER);
    std::fs::write(dir.join(format!("{key}.bin")), bytes).expect("cached bytes");
    std::fs::write(dir.join(format!("{key}.type")), content_type).expect("cached type");
}

// ------------------------------------------------------------------ image proxy

#[tokio::test]
async fn image_proxy_serves_cached_bytes_and_clears() {
    let _guard = seam().await;
    let cache = temp_cache("images");
    init_cache(&cache).await;

    let expected = vec![9u8, 8, 7, 6];
    seed_cover(&cache, &expected, "image/png").await;

    let local = api::image_proxy_url(ALLOWED_COVER.to_string())
        .await
        .expect("local url");
    assert!(local.starts_with("http://127.0.0.1:"), "{local}");
    assert!(local.contains("/img?u="), "{local}");

    // The cache answers without touching the CDN.
    let client = reqwest::Client::new();
    let response = client.get(&local).send().await.expect("proxy reachable");
    assert_eq!(200, response.status().as_u16());
    assert_eq!("image/png", response.headers()["content-type"]);
    assert_eq!(expected, response.bytes().await.unwrap().to_vec());

    let freed = api::clear_image_cache().await.expect("clear");
    assert!(freed >= 4, "expected cached bytes to be freed, got {freed}");
    let diagnostics = api::diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(0, diagnostics.cache_bytes);

    // With the cache gone the proxy has to refuse a loopback fixture: the SSRF
    // allowlist only ever reaches allowlisted CDN hosts.
    let loopback = "http://127.0.0.1:9/cover.png".to_string();
    let local = api::image_proxy_url(loopback).await.expect("local url");
    let refused = client.get(&local).send().await.expect("proxy reachable");
    assert_eq!(502, refused.status().as_u16());
}

#[tokio::test]
async fn image_proxy_rejects_non_http_urls() {
    let _guard = seam().await;
    let error = api::image_proxy_url("file:///etc/passwd".to_string())
        .await
        .expect_err("file URLs must not be proxied");
    assert!(
        error.to_string().contains("unsupported image scheme"),
        "{error}"
    );
}

// ----------------------------------------------------------------- stream proxy

fn ladder_json(video_id: &str, source: &str) -> String {
    format!(
        r#"{{"code":0,"data":{{"1004":{{"{video_id}":{{"video_model":{{"video_list":[
          {{"codec_type":"h264","quality_desc":"720P","main_url":"{source}"}}
        ]}}}}}}}}}}"#
    )
}

#[tokio::test]
async fn stream_proxy_serves_the_source_and_stops() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    let source = vec![1u8, 2, 3, 4, 5, 6, 7, 8];
    Mock::given(method("GET"))
        .and(path("/media.mp4"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(source.clone()))
        .mount(&server)
        .await;
    let ladder = ladder_json("1001", &format!("{}/media.mp4", server.uri()));
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/player/v1"))
        .respond_with(ResponseTemplate::new(200).set_body_string(ladder))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"1905892595378491","install_id":"1905892595382587","device_token":"t"}"#,
        ))
        .mount(&server)
        .await;

    std::env::set_var("REDFRUIT_MODEL_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );
    init_cache(&temp_cache("stream")).await;

    let active = api::start_stream_proxy("1001".to_string(), 1080, true, 1080)
        .await
        .expect("active stream");
    assert_eq!("720P", active.quality);
    assert!(active.local_url.starts_with("http://127.0.0.1:"));
    assert!(
        active.local_url.contains("/stream/"),
        "{}",
        active.local_url
    );

    let body = reqwest::get(active.local_url.clone())
        .await
        .expect("stream reachable")
        .bytes()
        .await
        .expect("stream body");
    assert_eq!(source, body.to_vec());

    let active_streams = api::diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(1, active_streams.active_streams);

    api::stop_stream_proxy(active.token.clone())
        .await
        .expect("stop");

    // The slot is gone, so the token 404s even though the engine keeps serving.
    let after = reqwest::get(&active.local_url)
        .await
        .expect("listener alive");
    assert_eq!(404, after.status().as_u16());

    // Stopping an unknown token is an error, not a silent success.
    assert!(api::stop_stream_proxy(active.token).await.is_err());
    std::env::remove_var("REDFRUIT_MODEL_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

// ------------------------------------------------------------------ phone input

/// The LAN URL the phone form lives at, re-targeted at loopback: the listener
/// binds 0.0.0.0, so the same port answers on 127.0.0.1.
fn loopback_url(lan_url: &str) -> (String, String) {
    let parsed = reqwest::Url::parse(lan_url).expect("session url");
    let port = parsed.port().expect("session port");
    let path = parsed.path().trim_start_matches('/').to_string();
    (format!("http://127.0.0.1:{port}/{path}"), path)
}

#[tokio::test]
async fn phone_input_accepts_a_query_from_the_lan_form() {
    let _guard = seam().await;
    // A public loopback address is refused; a private RFC1918 address is the
    // only thing a phone on the same LAN can actually reach.
    assert!(api::start_phone_input("127.0.0.1".to_string())
        .await
        .is_err());

    let session = api::start_phone_input("192.168.1.50".to_string())
        .await
        .expect("session");
    assert!(
        session.url.starts_with("http://192.168.1.50:"),
        "{}",
        session.url
    );
    assert!(session.url.ends_with(&session.token), "{}", session.url);

    let before = api::poll_phone_input(session.token.clone())
        .await
        .expect("poll");
    assert!(before.is_none());

    let (form_url, _) = loopback_url(&session.url);
    let client = reqwest::Client::new();
    let form = client.get(&form_url).send().await.expect("form reachable");
    assert_eq!(200, form.status().as_u16());
    assert!(form.text().await.unwrap().contains("submit"));

    let submitted = client
        .post(format!("{form_url}/submit"))
        .header("content-type", "application/x-www-form-urlencoded")
        .body("query=dark+comedy")
        .send()
        .await
        .expect("submit reachable");
    assert_eq!(200, submitted.status().as_u16());

    let after = api::poll_phone_input(session.token.clone())
        .await
        .expect("poll");
    assert_eq!(Some("dark comedy".to_string()), after);

    api::stop_phone_input().await.expect("stop");
}

// ------------------------------------------------------------------ cloud sync

#[tokio::test]
async fn cloud_favorites_profile_and_progress_carry_the_cookie() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/user/info/v1/"))
        .and(header("cookie", "sid=abc"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(r#"{"user_id":"u7","biz_user_id":"b7","name":"Viewer"}"#),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookshelf/video/info/v1/"))
        .and(header("cookie", "sid=abc"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"video_shelf_info":{"video_list":[{"item_id":"s1","title":"Shelf Drama","cover_url":"c.jpg"}]}}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/reading/bookapi/read_progress/upload/v1/"))
        .and(header("cookie", "sid=abc"))
        .respond_with(ResponseTemplate::new(200).set_body_string("{}"))
        .mount(&server)
        .await;

    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    let credentials = serde_json::json!({ "cookie": "sid=abc" }).to_string();

    let profile = api::account_profile(credentials.clone())
        .await
        .expect("profile");
    assert_eq!("u7", profile.user_id);
    assert_eq!("Viewer", profile.name);

    let favorites = api::cloud_favorites(credentials.clone())
        .await
        .expect("favorites");
    assert_eq!(1, favorites.len());
    assert_eq!("Shelf Drama", favorites[0].title);

    api::upload_cloud_progress(
        credentials,
        CloudProgressDto {
            series_id: "s1".into(),
            episode_id: "e2".into(),
            vid_index: 0,
            current_play_ms: 1000,
            total_ms: 4000,
            progress_rate: 0.25,
            read_timestamp_ms: 99,
        },
        24,
    )
    .await
    .expect("upload progress");

    std::env::remove_var("REDFRUIT_API_BASE");
}

#[tokio::test]
async fn cloud_calls_without_a_cookie_fail_loudly() {
    let _guard = seam().await;
    let error = api::cloud_favorites("{}".to_string())
        .await
        .expect_err("no cookie means no account call");
    assert!(error.to_string().contains("no cookie"), "{error}");
}

// ------------------------------------------------------------ device identity

#[tokio::test]
async fn reset_device_identity_registers_and_returns_the_new_id() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"1905892595378491","install_id":"1905892595382587","device_token":"t"}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let device_id = api::reset_device_identity().await.expect("device id");
    assert_eq!("1905892595378491", device_id);

    let diagnostics: DiagnosticsDto = api::diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!("1905892595378491", diagnostics.device_id);
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}
