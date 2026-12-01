// SPDX-License-Identifier: GPL-3.0-only
//! Offline coverage for the surfaces the adapter serves from loopback:
//! image proxy + cache, decrypted stream proxy, LAN phone input, cloud sync and
//! device re-registration. Every upstream is a local `wiremock`.

use redfruit_ffi::api::call;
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
    let args = serde_json::json!({ "cache_dir": dir.to_string_lossy() }).to_string();
    call("init".to_string(), args).await.expect("init");
}

// ------------------------------------------------------------------ image proxy

#[tokio::test]
async fn image_proxy_serves_caches_and_clears() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/cover.png"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_bytes(vec![9u8, 8, 7, 6])
                .insert_header("content-type", "image/png"),
        )
        .mount(&server)
        .await;

    let cache = temp_cache("images");
    init_cache(&cache).await;

    let raw = format!("{}/cover.png", server.uri());
    let args = serde_json::json!({ "raw_https_url": raw }).to_string();
    let local: String =
        serde_json::from_str(&call("image_proxy_url".to_string(), args).await.unwrap())
            .expect("local url");
    assert!(local.starts_with("http://127.0.0.1:"), "{local}");

    let client = reqwest::Client::new();
    let first = client.get(&local).send().await.unwrap();
    assert_eq!(200, first.status().as_u16());
    assert_eq!("image/png", first.headers()["content-type"]);
    assert_eq!(vec![9u8, 8, 7, 6], first.bytes().await.unwrap().to_vec());

    // Upstream is gone: the second read must be served from disk.
    server.reset().await;
    let second = client.get(&local).send().await.unwrap();
    assert_eq!(200, second.status().as_u16());
    assert_eq!(vec![9u8, 8, 7, 6], second.bytes().await.unwrap().to_vec());

    let freed: u64 = serde_json::from_str(
        &call("clear_image_cache".to_string(), "{}".into())
            .await
            .unwrap(),
    )
    .expect("freed bytes");
    assert!(freed >= 4, "expected cached bytes to be freed, got {freed}");
    let diagnostics: redfruit_ffi::dto::DiagnosticsDto = serde_json::from_str(
        &call("diagnostics_snapshot".to_string(), "{}".into())
            .await
            .unwrap(),
    )
    .expect("diagnostics");
    assert_eq!(0, diagnostics.cache_bytes);
}

#[tokio::test]
async fn image_proxy_rejects_non_http_urls() {
    let _guard = seam().await;
    let error = call(
        "image_proxy_url".to_string(),
        serde_json::json!({ "raw_https_url": "file:///etc/passwd" }).to_string(),
    )
    .await
    .expect_err("file URLs must not be proxied");
    assert!(error.contains("unsupported image scheme"), "{error}");
}

// ----------------------------------------------------------------- stream proxy

const LADDER: &str = r#"{"video_model":{"video_list":{
  "h264":{"codec_type":"h264","quality_desc":"720P","main_url":"__SOURCE__"}
}}}"#;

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
    let ladder = LADDER.replace("__SOURCE__", &format!("{}/media.mp4", server.uri()));
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
        .respond_with(ResponseTemplate::new(200).set_body_string(ladder))
        .mount(&server)
        .await;

    std::env::set_var("REDFRUIT_MODEL_BASE", server.uri());

    let args = serde_json::json!({
        "video_id": "1001",
        "max_quality": 1080,
        "supports_hevc": true,
        "max_height": 1080,
    })
    .to_string();
    let active: redfruit_ffi::dto::ActiveStreamDto =
        serde_json::from_str(&call("start_stream_proxy".to_string(), args).await.unwrap())
            .expect("active stream");
    assert_eq!("720P", active.quality);
    assert!(active.local_url.starts_with("http://127.0.0.1:"));

    let body = reqwest::get(active.local_url.clone())
        .await
        .unwrap()
        .bytes()
        .await
        .unwrap();
    assert_eq!(source, body.to_vec());

    let stop = serde_json::json!({ "token": active.token }).to_string();
    call("stop_stream_proxy".to_string(), stop).await.unwrap();

    // The listener is gone once stopped.
    assert!(reqwest::get(&active.local_url).await.is_err());
    std::env::remove_var("REDFRUIT_MODEL_BASE");
}

// ------------------------------------------------------------------ phone input

#[tokio::test]
async fn phone_input_accepts_a_query_from_the_lan_form() {
    let _guard = seam().await;
    let session: redfruit_ffi::dto::PhoneInputSessionDto = serde_json::from_str(
        &call(
            "start_phone_input".to_string(),
            serde_json::json!({ "lan_ipv4": "127.0.0.1" }).to_string(),
        )
        .await
        .unwrap(),
    )
    .expect("session");
    assert!(
        session.url.ends_with(&format!("/{}", session.token)),
        "{}",
        session.url
    );

    let poll = serde_json::json!({ "token": session.token }).to_string();
    let before: Option<String> = serde_json::from_str(
        &call("poll_phone_input".to_string(), poll.clone())
            .await
            .unwrap(),
    )
    .unwrap();
    assert!(before.is_none());

    let client = reqwest::Client::new();
    let form = client.get(&session.url).send().await.unwrap();
    assert_eq!(200, form.status().as_u16());
    assert!(form.text().await.unwrap().contains("submit"));

    let submitted = client
        .post(format!("{}/submit", session.url))
        .header("content-type", "application/x-www-form-urlencoded")
        .body("query=dark+comedy")
        .send()
        .await
        .unwrap();
    assert_eq!(200, submitted.status().as_u16());

    let after: Option<String> =
        serde_json::from_str(&call("poll_phone_input".to_string(), poll).await.unwrap()).unwrap();
    assert_eq!(Some("dark comedy".to_string()), after);

    call("stop_phone_input".to_string(), "{}".into())
        .await
        .unwrap();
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

    let profile: redfruit_ffi::dto::AccountProfileDto = serde_json::from_str(
        &call(
            "account_profile".to_string(),
            serde_json::json!({ "credentials_json": credentials }).to_string(),
        )
        .await
        .unwrap(),
    )
    .expect("profile");
    assert_eq!("u7", profile.user_id);
    assert_eq!("Viewer", profile.name);

    let favorites: Vec<redfruit_ffi::dto::SeriesCardDto> = serde_json::from_str(
        &call(
            "cloud_favorites".to_string(),
            serde_json::json!({ "credentials_json": credentials }).to_string(),
        )
        .await
        .unwrap(),
    )
    .unwrap();
    assert_eq!(1, favorites.len());
    assert_eq!("Shelf Drama", favorites[0].title);

    let progress = serde_json::json!({
        "credentials_json": credentials,
        "episode_count": 24,
        "progress": {
            "series_id": "s1",
            "episode_id": "e2",
            "vid_index": 0,
            "current_play_ms": 1000,
            "total_ms": 4000,
            "progress_rate": 0.25,
            "read_timestamp_ms": 99,
        },
    })
    .to_string();
    call("upload_cloud_progress".to_string(), progress)
        .await
        .unwrap();

    std::env::remove_var("REDFRUIT_API_BASE");
}

#[tokio::test]
async fn cloud_calls_without_a_cookie_fail_loudly() {
    let _guard = seam().await;
    let error = call(
        "cloud_favorites".to_string(),
        serde_json::json!({ "credentials_json": "{}" }).to_string(),
    )
    .await
    .expect_err("no cookie means no account call");
    assert!(error.contains("no cookie"), "{error}");
}

// ------------------------------------------------------------ device identity

#[tokio::test]
async fn reset_device_identity_registers_and_returns_the_new_id() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(
            ResponseTemplate::new(200).set_body_string(
                r#"{"device_id":"d_new","install_id":"i_new","device_token":"t"}"#,
            ),
        )
        .mount(&server)
        .await;
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let device_id: String = serde_json::from_str(
        &call("reset_device_identity".to_string(), "{}".into())
            .await
            .unwrap(),
    )
    .expect("device id");
    assert_eq!("d_new", device_id);

    let diagnostics: redfruit_ffi::dto::DiagnosticsDto = serde_json::from_str(
        &call("diagnostics_snapshot".to_string(), "{}".into())
            .await
            .unwrap(),
    )
    .expect("diagnostics");
    assert_eq!("d_new", diagnostics.device_id);
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}
