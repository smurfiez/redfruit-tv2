// SPDX-License-Identifier: GPL-3.0-only
//! Offline coverage for the surfaces the adapter serves from loopback:
//! image proxy + cache, decrypted stream proxy, LAN phone input, cloud sync and
//! device re-registration. Every upstream is a local `wiremock`.

use redfruit_engine::local_srv::image_proxy::ImageCache;
use redfruit_engine::local_srv::video_cache::VideoCache;
use redfruit_ffi::api;
use redfruit_ffi::dto::{CloudProgressDto, DiagnosticsDto};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;
use wiremock::matchers::{header, method, path, query_param};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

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
    let dir = cache_dir.join("cover_cache");
    std::fs::create_dir_all(&dir).expect("cover_cache dir");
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

    // Storage & Cache clears the general cache but leaves cover art alone.
    let freed = api::clear_image_cache().await.expect("clear");
    assert_eq!(0, freed);
    let diagnostics = api::diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(0, diagnostics.cache_bytes);
    assert_eq!(4, diagnostics.cover_cache_bytes);
    let cover_freed = api::clear_cover_cache().await.expect("clear covers");
    assert_eq!(4, cover_freed);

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

/// Same ladder shape with an explicit backup source (`backup_url_1`).
fn ladder_json_with_backup(video_id: &str, source: &str, backup: &str) -> String {
    format!(
        r#"{{"code":0,"data":{{"1004":{{"{video_id}":{{"video_model":{{"video_list":[
          {{"codec_type":"h264","quality_desc":"720P","main_url":"{source}","backup_url_1":"{backup}"}}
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
        .and(path("/novel/player/multi_video_model/preload/v1"))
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

/// A CDN edge answering `302 Found` must be followed by the header probe and
/// the stream proxy, instead of surfacing "playback source answered HTTP 302".
#[tokio::test]
async fn stream_proxy_follows_302_redirect_on_media_source() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    let source = vec![11u8, 22, 33, 44, 55];
    Mock::given(method("GET"))
        .and(path("/redirect.mp4"))
        .respond_with(
            ResponseTemplate::new(302)
                .insert_header("location", format!("{}/media.mp4", server.uri())),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/media.mp4"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(source.clone()))
        .mount(&server)
        .await;
    let ladder = ladder_json("5001", &format!("{}/redirect.mp4", server.uri()));
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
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
    init_cache(&temp_cache("stream-redirect")).await;

    let active = api::start_stream_proxy("5001".to_string(), 1080, true, 1080)
        .await
        .expect("active stream through the 302");
    assert_eq!("720P", active.quality);
    let body = reqwest::get(active.local_url.clone())
        .await
        .expect("stream reachable")
        .bytes()
        .await
        .expect("stream body");
    assert_eq!(source, body.to_vec());

    api::stop_stream_proxy(active.token.clone())
        .await
        .expect("stop");
    std::env::remove_var("REDFRUIT_MODEL_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

/// A primary source that answers 5xx must transparently fail over to the
/// rendition's `backup_url_1` and stream the bytes from there.
#[tokio::test]
async fn stream_proxy_falls_back_to_backup_url_when_primary_probe_fails() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    let source = vec![9u8, 7, 5, 3, 1];
    Mock::given(method("GET"))
        .and(path("/primary.mp4"))
        .respond_with(ResponseTemplate::new(503).set_body_string("down"))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/backup.mp4"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(source.clone()))
        .mount(&server)
        .await;
    let ladder = ladder_json_with_backup(
        "6001",
        &format!("{}/primary.mp4", server.uri()),
        &format!("{}/backup.mp4", server.uri()),
    );
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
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
    init_cache(&temp_cache("stream-backup")).await;

    let active = api::start_stream_proxy("6001".to_string(), 1080, true, 1080)
        .await
        .expect("active stream via the backup URL");
    assert_eq!("720P", active.quality);
    let body = reqwest::get(active.local_url.clone())
        .await
        .expect("stream reachable")
        .bytes()
        .await
        .expect("stream body");
    assert_eq!(source, body.to_vec());

    api::stop_stream_proxy(active.token.clone())
        .await
        .expect("stop");
    std::env::remove_var("REDFRUIT_MODEL_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

// ------------------------------------------------------------ stream preload

/// A CDN that honours `Range` the way the real one does and counts every hit,
/// so tests can prove a serve never touched the upstream again.
struct RangeCdn {
    body: Vec<u8>,
    hits: Arc<AtomicUsize>,
    /// Per-response stall, so tests can cancel a download mid-flight.
    delay: Duration,
}

impl Respond for RangeCdn {
    fn respond(&self, request: &Request) -> ResponseTemplate {
        self.hits.fetch_add(1, Ordering::SeqCst);
        if !self.delay.is_zero() {
            std::thread::sleep(self.delay);
        }
        let range = request
            .headers
            .get("range")
            .and_then(|value| value.to_str().ok())
            .unwrap_or("")
            .trim()
            .to_string();
        let spec = range.strip_prefix("bytes=").unwrap_or("");
        let (from, to) = spec.split_once('-').unwrap_or(("0", ""));
        let start: usize = from.parse().unwrap_or(0);
        let end: usize = to
            .parse()
            .unwrap_or_else(|_| self.body.len().saturating_sub(1));
        let last = end.min(self.body.len().saturating_sub(1));
        ResponseTemplate::new(206)
            .insert_header("content-type", "video/mp4")
            .insert_header(
                "content-range",
                format!("bytes {start}-{last}/{}", self.body.len()),
            )
            .set_body_bytes(self.body[start..=last].to_vec())
    }
}

/// The playback-model endpoint, counting every hit.
struct CountingLadder {
    body: String,
    hits: Arc<AtomicUsize>,
}

impl Respond for CountingLadder {
    fn respond(&self, _request: &Request) -> ResponseTemplate {
        self.hits.fetch_add(1, Ordering::SeqCst);
        ResponseTemplate::new(200).set_body_string(self.body.clone())
    }
}

/// The playback-model endpoint with an artificial response delay and the
/// instant the request arrived, so a test can prove the engine returned
/// *while* the ladder request was still in flight (setup runs in the spawned
/// preload task, not inline in the call).
struct DelayedLadder {
    body: String,
    delay: Duration,
    received_at: Arc<std::sync::Mutex<Option<std::time::Instant>>>,
}

impl Respond for DelayedLadder {
    fn respond(&self, _request: &Request) -> ResponseTemplate {
        *self.received_at.lock().expect("ladder arrival lock") = Some(std::time::Instant::now());
        ResponseTemplate::new(200)
            .set_body_string(self.body.clone())
            .set_delay(self.delay)
    }
}

fn big_plaintext(len: usize) -> Vec<u8> {
    (0..len).map(|i| (i % 251) as u8).collect()
}

/// The disk key the engine derives for these exact decoding knobs.
fn expected_disk_key(video_id: &str, max_quality: i32, max_height: u32) -> String {
    let height = max_quality.min(max_height as i32).min(2160);
    VideoCache::key(video_id, max_quality, true, height as u32)
}

/// Mount model + device-register mocks and point the engine at the mock host.
async fn mount_playback_upstream(server: &MockServer, ladder: String) {
    // The batch preload primary and the legacy `player` fallback both answer
    // with the same batch body.
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
        .respond_with(CountingLadder {
            body: ladder.clone(),
            hits: Arc::new(AtomicUsize::new(0)),
        })
        .mount(server)
        .await;
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/player/v1"))
        .respond_with(CountingLadder {
            body: ladder,
            hits: Arc::new(AtomicUsize::new(0)),
        })
        .mount(server)
        .await;
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"1905892595378491","install_id":"1905892595382587","device_token":"t"}"#,
        ))
        .mount(server)
        .await;
    std::env::set_var("REDFRUIT_MODEL_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );
}

/// Poll until the episode is fully finalized on disk (`open_complete`).
async fn wait_for_cached(cache_dir: &std::path::Path, key: &str, total: u64) {
    let cache = VideoCache::new(cache_dir);
    let deadline = std::time::Instant::now() + Duration::from_secs(20);
    loop {
        if let Some((_, meta)) = cache.open_complete(key).await {
            assert_eq!(total, meta.total, "cached file length");
            return;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "preload never finalized {key}"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

#[tokio::test]
async fn preload_stream_proxy_caches_decrypted_episode_and_start_serves_from_disk() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    let plaintext = big_plaintext(1_572_864); // 1.5 MiB: probe + 3 range chunks
    let cdn_hits = Arc::new(AtomicUsize::new(0));
    Mock::given(method("GET"))
        .and(path("/media.mp4"))
        .respond_with(RangeCdn {
            body: plaintext.clone(),
            hits: Arc::clone(&cdn_hits),
            delay: Duration::ZERO,
        })
        .mount(&server)
        .await;
    let ladder = ladder_json("2001", &format!("{}/media.mp4", server.uri()));
    mount_playback_upstream(&server, ladder).await;
    let cache_dir = temp_cache("preload");
    init_cache(&cache_dir).await;

    api::preload_stream_proxy("2001".to_string(), 1080, true, 1080)
        .await
        .expect("preload");
    let total = plaintext.len() as u64;
    let deadline = std::time::Instant::now() + Duration::from_secs(20);
    loop {
        let diagnostics: DiagnosticsDto = api::diagnostics_snapshot().await.expect("diagnostics");
        if diagnostics.cache_bytes >= total {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "preload never reached the full episode size"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    wait_for_cached(
        &cache_dir.join("video_cache"),
        &expected_disk_key("2001", 1080, 1080),
        total,
    )
    .await;

    // Playback for the preloaded stream must not ask the network again.
    let cdn_before = cdn_hits.load(Ordering::SeqCst);
    let active = api::start_stream_proxy("2001".to_string(), 1080, true, 1080)
        .await
        .expect("active stream");
    assert_eq!("720P", active.quality);
    let body = reqwest::get(active.local_url.clone())
        .await
        .expect("stream reachable")
        .bytes()
        .await
        .expect("stream body")
        .to_vec();
    assert_eq!(plaintext, body, "disk-served bytes must equal the source");
    assert_eq!(
        cdn_before,
        cdn_hits.load(Ordering::SeqCst),
        "start_stream_proxy + GET must make zero CDN requests"
    );
    // Leave the shared engine clean for the other tests in this binary.
    api::stop_stream_proxy(active.token)
        .await
        .expect("stop disk-served stream");

    let freed = api::clear_image_cache().await.expect("clear");
    assert!(
        freed >= total,
        "expected the episode bytes freed, got {freed}"
    );
    let diagnostics = api::diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(0, diagnostics.cache_bytes);

    std::env::remove_var("REDFRUIT_MODEL_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

#[tokio::test]
async fn preload_stream_proxy_does_not_reuse_mismatched_quality() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    let plaintext = big_plaintext(1_572_864);
    let cdn_hits = Arc::new(AtomicUsize::new(0));
    Mock::given(method("GET"))
        .and(path("/media.mp4"))
        .respond_with(RangeCdn {
            body: plaintext.clone(),
            hits: Arc::clone(&cdn_hits),
            delay: Duration::ZERO,
        })
        .mount(&server)
        .await;
    let ladder = ladder_json("2001", &format!("{}/media.mp4", server.uri()));
    mount_playback_upstream(&server, ladder).await;
    let cache_dir = temp_cache("preload-quality");
    init_cache(&cache_dir).await;

    api::preload_stream_proxy("2001".to_string(), 1080, true, 1080)
        .await
        .expect("preload at 1080");
    wait_for_cached(
        &cache_dir.join("video_cache"),
        &expected_disk_key("2001", 1080, 1080),
        plaintext.len() as u64,
    )
    .await;

    // Asking for a different quality must go cold: a disk hit would make zero
    // CDN requests, and a fresh probe is proof it did not reuse the 1080 cache.
    let cdn_before = cdn_hits.load(Ordering::SeqCst);
    let active = api::start_stream_proxy("2001".to_string(), 720, true, 1080)
        .await
        .expect("active stream at 720");
    let body = reqwest::get(active.local_url.clone())
        .await
        .expect("stream reachable")
        .bytes()
        .await
        .expect("stream body")
        .to_vec();
    assert_eq!(plaintext, body);
    assert!(
        cdn_hits.load(Ordering::SeqCst) > cdn_before,
        "720 must not reuse the 1080 disk cache"
    );
    // Leave the shared engine clean for the other tests in this binary.
    api::stop_stream_proxy(active.token)
        .await
        .expect("stop 720 stream");

    std::env::remove_var("REDFRUIT_MODEL_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

#[tokio::test]
async fn cancel_stream_preload_stops_in_flight_download() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    // 6 MiB of samples at 150 ms per chunk response: the download cannot
    // finish before the test cancels it.
    let plaintext = big_plaintext(6 * 1024 * 1024);
    let cdn_hits = Arc::new(AtomicUsize::new(0));
    Mock::given(method("GET"))
        .and(path("/media.mp4"))
        .respond_with(RangeCdn {
            body: plaintext.clone(),
            hits: Arc::clone(&cdn_hits),
            delay: Duration::from_millis(150),
        })
        .mount(&server)
        .await;
    let ladder = ladder_json("3001", &format!("{}/media.mp4", server.uri()));
    mount_playback_upstream(&server, ladder).await;
    let cache_dir = temp_cache("preload-cancel");
    init_cache(&cache_dir).await;

    api::preload_stream_proxy("3001".to_string(), 1080, true, 1080)
        .await
        .expect("preload");
    api::cancel_stream_preload().await.expect("cancel");

    // Nothing must be finalized and no `.part`/`.tmp` file may leak.
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        let mut leaked = Vec::new();
        if let Ok(entries) = std::fs::read_dir(cache_dir.join("video_cache")) {
            for entry in entries.flatten() {
                let path = entry.path();
                let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
                if matches!(ext, "part" | "tmp" | "mp4" | "meta") {
                    leaked.push(path);
                }
            }
        }
        if leaked.is_empty() {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "cancel leaked cache artifacts: {leaked:?}"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    // And the cancelled downloader must stop asking the CDN for chunks.
    let hits_after_cancel = cdn_hits.load(Ordering::SeqCst);
    tokio::time::sleep(Duration::from_millis(700)).await;
    assert_eq!(
        hits_after_cancel,
        cdn_hits.load(Ordering::SeqCst),
        "cancelled preload must not fetch more chunks"
    );

    std::env::remove_var("REDFRUIT_MODEL_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

/// Regression: a cancel issued while the preload SETUP is still in flight
/// (delayed model endpoint) must stop the task — the entry is registered
/// before any network await, so the cancel aborts the setup instead of being
/// silently dropped while the download spawns anyway. A later preload for the
/// same episode must not be blocked by the cancelled task.
#[tokio::test]
async fn cancel_stream_preload_stops_preload_during_setup() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    // 6 MiB: well beyond the probe, so reaching the chunk loop would show up
    // as extra CDN hits.
    let plaintext = big_plaintext(6 * 1024 * 1024);
    let cdn_hits = Arc::new(AtomicUsize::new(0));
    Mock::given(method("GET"))
        .and(path("/media.mp4"))
        .respond_with(RangeCdn {
            body: plaintext.clone(),
            hits: Arc::clone(&cdn_hits),
            delay: Duration::ZERO,
        })
        .mount(&server)
        .await;
    // The model endpoint stalls long enough that the cancel lands while the
    // setup is still inside the ladder request — the window the old inline
    // setup left invisible to `cancel_stream_preload`.
    let ladder = ladder_json("4001", &format!("{}/media.mp4", server.uri()));
    let ladder_received: Arc<std::sync::Mutex<Option<std::time::Instant>>> =
        Arc::new(std::sync::Mutex::new(None));
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
        .respond_with(DelayedLadder {
            body: ladder,
            delay: Duration::from_millis(300),
            received_at: Arc::clone(&ladder_received),
        })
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
    let cache_dir = temp_cache("preload-cancel-setup");
    init_cache(&cache_dir).await;

    api::preload_stream_proxy("4001".to_string(), 1080, true, 1080)
        .await
        .expect("preload");

    // The call must have returned while the ladder request was still in
    // flight: `respond()` runs at arrival and wiremock holds the response for
    // the delay. The pre-fix inline setup only returned *after* the ladder
    // response arrived, so this is the assertion that fails against it.
    let arrival_deadline = std::time::Instant::now() + Duration::from_secs(2);
    let received = loop {
        if let Some(at) = *ladder_received.lock().expect("ladder arrival lock") {
            break at;
        }
        assert!(
            std::time::Instant::now() < arrival_deadline,
            "the ladder request never reached the mock"
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    };
    assert!(
        received.elapsed() < Duration::from_millis(300),
        "preload returned only after the ladder response arrived: setup ran inline"
    );

    api::cancel_stream_preload().await.expect("cancel");

    // The CDN counter must freeze at its cancel-time level: the aborted setup
    // may at most have had one probe request in flight, never chunk fetches.
    let hits_after_cancel = cdn_hits.load(Ordering::SeqCst);
    assert!(
        hits_after_cancel <= 1,
        "setup must not reach the chunk loop before the cancel, got {hits_after_cancel}"
    );
    tokio::time::sleep(Duration::from_millis(700)).await;
    assert_eq!(
        hits_after_cancel,
        cdn_hits.load(Ordering::SeqCst),
        "cancelled preload must not fetch chunks during setup"
    );

    // And nothing may be finalized nor any `.part`/`.tmp` file may leak.
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        let mut leaked = Vec::new();
        if let Ok(entries) = std::fs::read_dir(cache_dir.join("video_cache")) {
            for entry in entries.flatten() {
                let path = entry.path();
                let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
                if matches!(ext, "part" | "tmp" | "mp4" | "meta") {
                    leaked.push(path);
                }
            }
        }
        if leaked.is_empty() {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "cancelled setup leaked cache artifacts: {leaked:?}"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    // The cancelled task must not block a later preload of the same episode:
    // it completes and lands in the disk cache.
    api::preload_stream_proxy("4001".to_string(), 1080, true, 1080)
        .await
        .expect("re-preload after cancel");
    wait_for_cached(
        &cache_dir.join("video_cache"),
        &expected_disk_key("4001", 1080, 1080),
        plaintext.len() as u64,
    )
    .await;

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
        .expect("poll")
        .expect("a query arrived");
    assert_eq!("dark comedy", after.query.expect("query").query);

    // A foreign token can never publish into someone else's page.
    assert!(api::publish_phone_results(
        "not-the-token".to_string(),
        1,
        Vec::new(),
        None
    )
    .await
    .is_err());

    api::stop_phone_input().await.expect("stop");
}

// ------------------------------------------------------------------ cloud sync

#[tokio::test]
async fn cloud_favorites_profile_and_progress_use_the_saved_device_and_wire_contract() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/user/info/v1/"))
        .and(header("cookie", "sid=abc"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"data":{"biz_user_id":"b7","user_name":"Viewer","avatar_url":"avatar.jpg"}}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookshelf/video/info/v1/"))
        .and(header("cookie", "sid=abc"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"data":{"video_shelf_info":[{"series_id":"123","series_title":"Shelf Drama","series_cover_url":"c.jpg","collect_time":1700000000}]}}"#,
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
    let credentials = serde_json::json!({
        "cookie": "sid=abc",
        "deviceId": "123456",
        "installId": "654321",
        "device": {
            "device_id": "stale-device",
            "iid": "stale-install",
            "cdid": "saved-cdid",
            "openudid": "saved-openudid"
        }
    })
    .to_string();

    let profile = api::account_profile(credentials.clone())
        .await
        .expect("profile");
    assert_eq!("b7", profile.user_id);
    assert_eq!("Viewer", profile.name);
    assert_eq!("avatar.jpg", profile.avatar_url);

    let favorites = api::cloud_favorites(credentials.clone())
        .await
        .expect("favorites");
    assert_eq!(1, favorites.len());
    assert_eq!("Shelf Drama", favorites[0].title);

    api::upload_cloud_progress(
        credentials,
        CloudProgressDto {
            series_id: "123".into(),
            episode_id: "456".into(),
            vid_index: 2,
            current_play_ms: 12_000,
            total_ms: 90_000,
            progress_rate: 0.1333,
            read_timestamp_ms: 1_700_000_000_000,
            title: String::new(),
            cover_url: String::new(),
        },
        40,
    )
    .await
    .expect("upload progress");

    let requests = recorded(&server).await;
    let profile_request = requests
        .iter()
        .find(|request| request.url.path() == "/reading/user/info/v1/")
        .expect("profile request");
    assert_cloud_version(profile_request, "72232", "7.2.2.32");
    assert_eq!("123456", query_of(profile_request, "device_id"));
    assert_eq!("654321", query_of(profile_request, "iid"));
    assert_eq!("saved-cdid", query_of(profile_request, "cdid"));
    assert_eq!("saved-openudid", query_of(profile_request, "openudid"));
    assert_eq!("", query_of(profile_request, "user_is_login"));

    let upload = requests
        .iter()
        .find(|request| request.url.path() == "/reading/bookapi/read_progress/upload/v1/")
        .expect("upload request");
    assert_cloud_version(upload, "73932", "7.3.9.32");
    assert_eq!("", query_of(upload, "user_is_login"));
    let body: serde_json::Value = serde_json::from_slice(&upload.body).expect("upload JSON");
    assert_eq!(
        body,
        serde_json::json!({
            "books": [{
                "book_id": "123",
                "item_id": "456",
                "vid_index": 3,
                "current_play_time": 12_000,
                "current_total_time": 90_000,
                "episode_count": 40,
                "read_timestamp_ms": 1_700_000_000_000_i64,
                "book_type": 2,
                "progress_rate": "0.1333",
                "player_cumulative_total_duration": 12_000
            }],
            "write_mode": 1
        })
    );

    std::env::remove_var("REDFRUIT_API_BASE");
}

#[tokio::test]
async fn account_profile_reports_a_distinct_error_when_cloud_account_is_not_provisioned() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/user/info/v1/"))
        .and(header("cookie", "sessionid=s1"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(r#"{"data":{"biz_user_id":"","user_name":"Passport Viewer"}}"#),
        )
        .mount(&server)
        .await;

    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var("REDFRUIT_PASSPORT_BASE", server.uri());
    let credentials = serde_json::json!({ "cookie": "sessionid=s1" }).to_string();

    let error = api::account_profile(credentials)
        .await
        .expect_err("an empty biz id must not fall back to passport");
    assert!(
        error.to_string().contains("AccountNotProvisioned"),
        "{error}"
    );
    let requests = recorded(&server).await;
    assert_eq!(1, requests.len());
    assert_eq!("/reading/user/info/v1/", requests[0].url.path());

    std::env::remove_var("REDFRUIT_API_BASE");
    std::env::remove_var("REDFRUIT_PASSPORT_BASE");
}

#[tokio::test]
async fn cloud_calls_without_a_cookie_fail_loudly() {
    let _guard = seam().await;
    let error = api::cloud_favorites("{}".to_string())
        .await
        .expect_err("no cookie means no account call");
    assert!(error.to_string().contains("no cookie"), "{error}");
}

#[tokio::test]
async fn authorized_qr_credentials_include_the_device_signing_identity() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/passport/web/get_qrcode/"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("set-cookie", "passport_csrf_token=csrf-secret; Path=/; HttpOnly")
                .set_body_string(
                    r#"{"data":{"token":"qr-token","qrcode_index_url":"https://hongguoduanju.com/qr","expire_time":120}}"#,
                ),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/passport/web/check_qrconnect/"))
        .and(header("cookie", "passport_csrf_token=csrf-secret"))
        .and(header("x-tt-passport-csrf-token", "csrf-secret"))
        .respond_with(
            ResponseTemplate::new(302)
                .insert_header("set-cookie", "sessionid=qr-session; Path=/; HttpOnly"),
        )
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_PASSPORT_BASE", server.uri());

    let session = api::qr_begin().await.expect("QR session");
    assert_eq!("qr-token", session.session_token);
    let status = api::qr_poll(session.session_token)
        .await
        .expect("authorized QR status");
    assert_eq!("authorized", status.state);
    let rendered = format!("{status:?}");
    assert!(!rendered.contains("qr-session"), "{rendered}");
    let credentials: serde_json::Value = serde_json::from_str(
        &status
            .credentials_json
            .expect("authorized status carries credentials"),
    )
    .expect("credentials JSON");
    assert!(credentials["cookie"]
        .as_str()
        .is_some_and(|cookie| cookie.contains("sessionid=qr-session")));
    assert!(credentials["deviceId"]
        .as_str()
        .is_some_and(|id| !id.is_empty()));
    assert!(credentials["installId"]
        .as_str()
        .is_some_and(|id| !id.is_empty()));
    assert_eq!(credentials["deviceId"], credentials["device"]["device_id"]);
    let persisted_install = credentials["device"]
        .get("install_id")
        .or_else(|| credentials["device"].get("iid"))
        .and_then(serde_json::Value::as_str)
        .unwrap_or_default();
    assert_eq!(credentials["installId"].as_str(), Some(persisted_install));

    let error = api::qr_poll("qr-token".into())
        .await
        .expect_err("authorized sessions are dropped after delivering credentials");
    assert!(error.to_string().contains("QrSessionMismatch"), "{error}");
    assert_eq!(2, recorded(&server).await.len());

    std::env::remove_var("REDFRUIT_PASSPORT_BASE");
}

#[tokio::test]
async fn qr_poll_rejects_a_stale_token_without_discarding_the_active_session() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/passport/web/get_qrcode/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"data":{"token":"current-token","qrcode_index_url":"https://hongguoduanju.com/qr","expire_time":120}}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/passport/web/check_qrconnect/"))
        .and(query_param("token", "current-token"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"data":{"status":"0"}}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_PASSPORT_BASE", server.uri());

    let session = api::qr_begin().await.expect("QR session");
    let error = api::qr_poll("stale-secret-token".into())
        .await
        .expect_err("a stale poll must not use the active cookie jar");
    assert!(error.to_string().contains("QrSessionMismatch"), "{error}");
    assert!(!error.to_string().contains("stale-secret-token"), "{error}");
    let status = api::qr_poll(session.session_token)
        .await
        .expect("the current session survives a stale poll");
    assert_eq!("pending", status.state);

    std::env::remove_var("REDFRUIT_PASSPORT_BASE");
}

#[tokio::test]
async fn cloud_favourite_and_reservation_mutations_use_exact_bodies() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/reading/bookapi/bookshelf/video/update/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string("{}"))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/reading/bookapi/search/uncover_subscribe/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string("{}"))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    let credentials = "sid=mutate".to_string();

    api::set_cloud_favorite(credentials.clone(), "123".into(), true)
        .await
        .expect("add favourite");
    api::set_cloud_favorite(credentials.clone(), "123".into(), false)
        .await
        .expect("remove favourite");
    let error = api::set_cloud_favorite(credentials.clone(), "series-123".into(), true)
        .await
        .expect_err("non-numeric favourite id");
    assert!(error.to_string().contains("decimal digits"), "{error}");
    api::reserve_upcoming(credentials, "123".into())
        .await
        .expect("reserve upcoming");

    let requests = recorded(&server).await;
    assert_eq!(3, requests.len(), "invalid ids never reach upstream");
    let favourites: Vec<&Request> = requests
        .iter()
        .filter(|request| request.url.path() == "/reading/bookapi/bookshelf/video/update/v1/")
        .collect();
    assert_eq!(2, favourites.len());
    for request in &favourites {
        assert_cloud_version(request, "73932", "7.3.9.32");
        assert_eq!("", query_of(request, "user_is_login"));
    }

    let add: serde_json::Value = serde_json::from_slice(&favourites[0].body).expect("add JSON");
    let add_entry = &add["update_bookshelf_video_list"][0];
    let modify_time = add_entry["modify_time"]
        .as_i64()
        .expect("numeric modify time");
    assert!(modify_time > 0);
    assert_eq!(
        add,
        serde_json::json!({
            "is_cancelled": false,
            "update_bookshelf_video_list": [{
                "book_id": "123",
                "book_type": 2,
                "modify_time": modify_time,
                "video_shelf_operate_type": 0
            }],
            "shark_extra": {
                "enter_from": "MainFragmentActivity",
                "previous_page": "",
                "page_list": "MainFragmentActivity",
                "is_active_behavior": "true",
                "inactive_type": "0"
            }
        })
    );
    let remove: serde_json::Value =
        serde_json::from_slice(&favourites[1].body).expect("remove JSON");
    assert_eq!(Some(false), remove["is_cancelled"].as_bool());
    assert_eq!(
        1,
        remove["update_bookshelf_video_list"][0]["video_shelf_operate_type"]
    );
    assert_eq!("", remove["update_bookshelf_video_list"][0]["group_name"]);
    assert!(add_entry.get("group_name").is_none());

    let reserve = requests
        .iter()
        .find(|request| request.url.path() == "/reading/bookapi/search/uncover_subscribe/v1/")
        .expect("reserve request");
    assert_eq!(
        Some("gzip"),
        reserve
            .headers
            .get("content-encoding")
            .and_then(|value| value.to_str().ok())
    );
    assert_ne!(
        reserve.body,
        br#"{"item_id":123,"item_type":3,"op_type":1,"subscribe_source":0}"#
    );
    use std::io::Read as _;
    let mut decoder = flate2::read::GzDecoder::new(reserve.body.as_slice());
    let mut decoded = String::new();
    decoder.read_to_string(&mut decoded).expect("gzip JSON");
    let reserve_body: serde_json::Value = serde_json::from_str(&decoded).expect("reserve JSON");
    assert_eq!(
        reserve_body,
        serde_json::json!({
            "item_id": 123,
            "item_type": 3,
            "op_type": 1,
            "subscribe_source": 0
        })
    );

    std::env::remove_var("REDFRUIT_API_BASE");
}

#[tokio::test]
async fn cloud_favorites_sort_by_collect_time_and_keep_the_newest_duplicate() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookshelf/video/info/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"data":{"video_shelf_info":[
                {"series_id":"1","series_title":"Old One","collect_time":1700000000},
                {"series_id":"2","series_title":"Two","collect_time":1700000300},
                {"series_id":"1","series_title":"New One","collect_time":1700000200}
            ]}}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    let cards = api::cloud_favorites("sid=favourites".into())
        .await
        .expect("favourites");
    let ids: Vec<&str> = cards.iter().map(|card| card.id.as_str()).collect();
    assert_eq!(["2", "1"], ids.as_slice());
    assert_eq!("New One", cards[1].title);

    std::env::remove_var("REDFRUIT_API_BASE");
}

#[tokio::test]
async fn cloud_reservations_send_all_params_namespace_unpublished_and_batch_badges() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/user/subscribe/list/v0/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":{"subscribe_items":[
                {"is_online":true,"subscribe_data":{"series_id":"700","video_data":{"series_id":"700","series_title":"Online Drama","cover":"https://cdn.test/700.jpg"}}},
                {"is_online":false,"subscribe_data":{"item_id":"701","video_data":{"title":"Unpublished Drama","cover":"https://cdn.test/701.jpg"}},"expected_rec_text":"Soon"}
            ]}}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/multi-detail/v1/"))
        .and(query_param("book_id", "700"))
        .and(query_param("book_type", "2"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":[{"book_id":"700","book_name":"Online Drama","thumb_url":"https://cdn.test/700.jpg","chapter_number":18}]}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    let online = api::cloud_reservations("sid=reservations".into(), true)
        .await
        .expect("online reservations");
    assert_eq!(1, online.len());
    assert_eq!("700", online[0].id);
    assert_eq!(18, online[0].episode_count);
    assert_eq!("全 18 集", online[0].badge);

    let offline = api::cloud_reservations("sid=reservations".into(), false)
        .await
        .expect("unpublished reservations");
    assert_eq!(1, offline.len());
    assert_eq!("reservation:701", offline[0].id);
    assert!(offline[0].upcoming);

    let requests = recorded(&server).await;
    let reservations: Vec<&Request> = requests
        .iter()
        .filter(|request| request.url.path() == "/reading/user/subscribe/list/v0/")
        .collect();
    assert_eq!(2, reservations.len());
    for (request, is_online) in reservations.iter().zip(["1", "0"]) {
        assert_eq!("0", query_of(request, "offset"));
        assert_eq!("20", query_of(request, "limit"));
        assert_eq!(is_online, query_of(request, "is_online"));
        assert_eq!("13", query_of(request, "tab_type"));
        assert_eq!("0", query_of(request, "subscribe_order_type"));
        assert_eq!("0", query_of(request, "swipe_type"));
        assert_eq!("false", query_of(request, "need_calendar_schema"));
        assert_eq!("0", query_of(request, "subscribe_offset"));
    }
    assert_eq!(
        1,
        requests
            .iter()
            .filter(|request| request.url.path() == "/reading/bookapi/multi-detail/v1/")
            .count(),
        "namespaced item-only reservations are not sent to multi-detail"
    );

    std::env::remove_var("REDFRUIT_API_BASE");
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

// ------------------------------------------------------------- catalog cursors

/// Every request a test's server saw, in arrival order.
async fn recorded(server: &MockServer) -> Vec<Request> {
    server.received_requests().await.expect("recorded requests")
}

/// One query parameter of a recorded request, empty when absent.
fn query_of(request: &Request, key: &str) -> String {
    request
        .url
        .query_pairs()
        .find(|(name, _)| name == key)
        .map(|(_, value)| value.to_string())
        .unwrap_or_default()
}

fn assert_cloud_version(request: &Request, code: &str, name: &str) {
    assert_eq!(code, query_of(request, "version_code"));
    assert_eq!(code, query_of(request, "manifest_version_code"));
    assert_eq!(code, query_of(request, "update_version_code"));
    assert_eq!(code, query_of(request, "pv_player"));
    assert_eq!(name, query_of(request, "version_name"));
}

/// The tab bootstrap screen the home page-1 chain reads first: two pinned
/// cards plus the unlimited-column opt-in (`bottom_unlimited` +
/// `client_template == 7`) that advertises a `cell/change/v1` flow.
const HOME_TAB_BODY: &str = r#"{"code":0,"data":{"tab_item":[{"tab_type":16,"session_id":"sess-home","bottom_unlimited":true,"client_template":7,"bookstore_id":"90001","version_tag":"v-2026-12","cell_data":[{"cell_id_str":"55001","cell_data":[{"video_data":[{"series_id":"8001","series_title":"Bootstrap One"},{"series_id":"8002","series_title":"Bootstrap Two"}]}]}]}]}}"#;

/// The dynamic recommendation page `cell/change/v1` answers.
const HOME_CELL_BODY: &str = r#"{"code":0,"data":{"cell_view":{"cell_id_str":"55002","cell_data":[{"video_data":[{"series_id":"9001","series_title":"Dynamic One"},{"series_id":"9002","series_title":"Dynamic Two"},{"series_id":"9003","series_title":"Dynamic Three"}]}]}}}"#;

async fn mount_home(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path(redfruit_engine::catalog::home::TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(HOME_TAB_BODY))
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path(redfruit_engine::catalog::home::CELL_CHANGE_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(HOME_CELL_BODY))
        .mount(server)
        .await;
}

/// Bug 1: page 1 chains the tab bootstrap into one `cell/change/v1` read and
/// leads the returned batch with the dynamic cards.
#[tokio::test]
async fn home_feed_page_one_chains_cell_change_and_leads_with_dynamic_cards() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_home(&server).await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    let page = api::home_feed(1, None).await.expect("home feed page 1");
    let ids: Vec<&str> = page.items.iter().map(|card| card.id.as_str()).collect();
    assert_eq!(
        ids,
        ["9001", "9002", "9003", "8001", "8002"],
        "dynamic recommendations must lead, bootstrap cards trail"
    );

    let requests = recorded(&server).await;
    let tab = requests
        .iter()
        .filter(|r| r.url.path() == redfruit_engine::catalog::home::TAB_PATH)
        .count();
    let cell = requests
        .iter()
        .filter(|r| r.url.path() == redfruit_engine::catalog::home::CELL_CHANGE_PATH)
        .count();
    assert_eq!(tab, 1, "page 1 reads the tab bootstrap once");
    assert_eq!(cell, 1, "page 1 chains one cell/change read");

    std::env::remove_var("REDFRUIT_API_BASE");
}

/// Bug 1: the second page-1 load (a D-pad refresh) must pass the ids the first
/// load delivered as `filter_ids`, so upstream answers something new.
#[tokio::test]
async fn home_feed_refresh_passes_previous_ids_in_filter_ids() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    mount_home(&server).await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    api::home_feed(1, None).await.expect("first load");
    api::home_feed(1, None).await.expect("refresh");

    let requests = recorded(&server).await;
    let cells: Vec<&Request> = requests
        .iter()
        .filter(|r| r.url.path() == redfruit_engine::catalog::home::CELL_CHANGE_PATH)
        .collect();
    assert_eq!(2, cells.len(), "one cell/change read per page-1 load");
    let filter_ids = query_of(cells[1], "filter_ids");
    assert!(
        filter_ids.contains("9001") && filter_ids.contains("8001"),
        "refresh must filter the ids the previous load delivered; filter_ids={filter_ids}"
    );

    std::env::remove_var("REDFRUIT_API_BASE");
}

/// Bug 1: a failing `cell/change/v1` degrades to the tab cards instead of
/// erroring the Home feed.
#[tokio::test]
async fn home_feed_falls_back_to_tab_when_cell_change_fails() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path(redfruit_engine::catalog::home::TAB_PATH))
        .respond_with(ResponseTemplate::new(200).set_body_string(HOME_TAB_BODY))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(redfruit_engine::catalog::home::CELL_CHANGE_PATH))
        .respond_with(ResponseTemplate::new(500))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    let page = api::home_feed(1, None).await.expect("tab fallback");
    let ids: Vec<&str> = page.items.iter().map(|card| card.id.as_str()).collect();
    assert_eq!(ids, ["8001", "8002"]);

    std::env::remove_var("REDFRUIT_API_BASE");
}

/// Bug 4: page 2 must resume the board — upstream's `next_offset`, its
/// `session_id`, and the delivered ids as `filter_ids` — instead of re-reading
/// the same page forever.
#[tokio::test]
async fn ranking_continues_offset_session_and_seen_across_pages() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    // `ensure_guest` registers once on the shared engine; mock it.
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"1914665926949008","install_id":"1914665927461008","device_token":"t"}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookmall/cell/change/v1/"))
        .and(query_param("offset", "0"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":{"has_more":true,"next_offset":10,"session_id":"sess-rank","cell_view":{"cell_data":[{"video_data":[{"series_id":"8801","series_title":"Rank One"},{"series_id":"8802","series_title":"Rank Two"}]}]}}}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookmall/cell/change/v1/"))
        .and(query_param("offset", "10"))
        .and(query_param("session_id", "sess-rank"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":{"has_more":false,"next_offset":20,"session_id":"sess-rank","cell_view":{"cell_data":[{"video_data":[{"series_id":"8803","series_title":"Rank Three"}]}]}}}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let page1 = api::ranking("all".into(), None, 1)
        .await
        .expect("rank page 1");
    let ids1: Vec<&str> = page1.items.iter().map(|card| card.id.as_str()).collect();
    assert_eq!(ids1, ["8801", "8802"]);
    assert!(page1.has_more);

    let page2 = api::ranking("all".into(), None, 2)
        .await
        .expect("rank page 2");
    let ids2: Vec<&str> = page2.items.iter().map(|card| card.id.as_str()).collect();
    assert_eq!(ids2, ["8803"]);

    let requests = recorded(&server).await;
    let second = requests
        .iter()
        .rev()
        .find(|r| r.url.path() == "/reading/bookapi/bookmall/cell/change/v1/")
        .expect("page 2 request");
    assert_eq!("10", query_of(second, "offset"));
    assert_eq!("sess-rank", query_of(second, "session_id"));
    let filter_ids = query_of(second, "filter_ids");
    assert!(
        filter_ids.contains("8801"),
        "page 2 must filter the ids page 1 delivered; filter_ids={filter_ids}"
    );

    std::env::remove_var("REDFRUIT_API_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

/// Bug 6: page 2 must resume the vendor search session — the `next_offset` the
/// first page echoed plus its `search_id` / `passback` tokens.
#[tokio::test]
async fn search_paginates_with_next_offset_search_id_and_passback() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"1914665926949008","install_id":"1914665927461008","device_token":"t"}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/search/tab/v"))
        .and(query_param("offset", "0"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"search_tabs":[{"tab_type":"11","has_more":true,"next_offset":6,"search_id":"sid-1","passback":"pb-1","data":[{"video_data":[{"series_id":"7001","series_title":"完美 上部"}]},{"video_data":[{"series_id":"7002","series_title":"完美 之下"}]}]}]}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/search/tab/v"))
        .and(query_param("offset", "6"))
        .and(query_param("search_id", "sid-1"))
        .and(query_param("passback", "pb-1"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"search_tabs":[{"tab_type":"11","has_more":false,"next_offset":12,"search_id":"sid-1","passback":"pb-2","data":[{"video_data":[{"series_id":"7003","series_title":"完美 第三部"}]}]}]}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let page1 = api::search("完美".into(), 1).await.expect("search page 1");
    let ids1: Vec<&str> = page1.items.iter().map(|card| card.id.as_str()).collect();
    assert_eq!(ids1, ["7001", "7002"]);
    assert!(page1.has_more);
    assert_eq!(page1.next_cursor.as_deref(), Some("6"));

    let page2 = api::search("完美".into(), 2).await.expect("search page 2");
    let ids2: Vec<&str> = page2.items.iter().map(|card| card.id.as_str()).collect();
    assert_eq!(ids2, ["7003"]);

    let requests = recorded(&server).await;
    let second = requests
        .iter()
        .rev()
        .find(|r| r.url.path() == "/reading/bookapi/search/tab/v")
        .expect("page 2 request");
    assert_eq!("6", query_of(second, "offset"));
    assert_eq!("sid-1", query_of(second, "search_id"));
    assert_eq!("pb-1", query_of(second, "passback"));

    std::env::remove_var("REDFRUIT_API_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}

/// Cloud history uses the current video_data envelope, converts upstream's
/// one-based index through the engine parser, and performs one batched metadata
/// read for all rows that need a title or cover.
#[tokio::test]
async fn cloud_history_reads_the_root_video_data_shape() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/read_progress/list/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"video_data":[
                {"series_id":"900","vid":"8001","vid_index":2,"current_play_time":1000,"current_total_time":4000,"last_watch_time":1700000000000}
            ]}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/multi-detail/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":[{"book_id":"900","book_name":"Root Drama","thumb_url":"https://cdn.test/900.jpg"}]}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    let credentials = serde_json::json!({ "cookie": "sid=root" }).to_string();

    let rows = api::cloud_history(credentials).await.expect("history");
    assert_eq!(1, rows.len());
    assert_eq!("900", rows[0].series_id);
    assert_eq!("8001", rows[0].episode_id);
    assert_eq!(1, rows[0].vid_index);
    assert_eq!("Root Drama", rows[0].title);
    assert_eq!("https://cdn.test/900.jpg", rows[0].cover_url);

    std::env::remove_var("REDFRUIT_API_BASE");
}

#[tokio::test]
async fn cloud_favorites_reads_the_flat_series_cover_url_shape() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookshelf/video/info/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":{"video_shelf_info":[
                {"video_data":{"series_id":"1","episode_cnt":12},"series_title":"第一部","series_cover_url":"https://example.com/a.jpg","collect_time":100}
            ]}}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    let credentials = serde_json::json!({ "cookie": "sid=fav" }).to_string();

    let rows = api::cloud_favorites(credentials).await.expect("favorites");
    assert_eq!(1, rows.len());
    assert_eq!("1", rows[0].id);
    assert_eq!("第一部", rows[0].title);
    assert_eq!("https://example.com/a.jpg", rows[0].cover_url);

    std::env::remove_var("REDFRUIT_API_BASE");
}

#[tokio::test]
async fn cloud_history_maps_video_data_and_enriches_with_one_batched_detail_read() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/read_progress/list/v1/"))
        .and(header("cookie", "sid=hist"))
        .and(query_param("book_types", "2"))
        .and(query_param("limit", "50"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":{"video_data":[
                {"series_id":"900","vid":"8001","vid_index":4,"current_play_time":1000,"current_total_time":4000,"last_watch_time":1700000000000,"series_title":"Cloud Drama"},
                {"book_id":"901","vid":"8002","vid_index":1,"current_play_time":10,"current_total_time":20,"last_watch_time":1700000000}
            ]}}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/multi-detail/v1/"))
        .and(query_param("book_id", "900,901"))
        .and(query_param("book_type", "2"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":[
                {"book_id":"900","book_name":"Detail Override","thumb_url":"https://cdn.test/900.jpg","chapter_number":30},
                {"book_id":"901","book_name":"Detail Title","thumb_url":"https://cdn.test/901.jpg","chapter_number":12}
            ]}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    let credentials = serde_json::json!({ "cookie": "sid=hist" }).to_string();

    let rows = api::cloud_history(credentials).await.expect("history");
    assert_eq!(2, rows.len());
    assert_eq!("Cloud Drama", rows[0].title);
    assert_eq!("https://cdn.test/900.jpg", rows[0].cover_url);
    assert_eq!("8001", rows[0].episode_id);
    assert_eq!(3, rows[0].vid_index);
    assert_eq!("Detail Title", rows[1].title);
    assert_eq!("https://cdn.test/901.jpg", rows[1].cover_url);
    assert_eq!(0, rows[1].vid_index);
    assert_eq!(1_700_000_000_000, rows[1].read_timestamp_ms);

    let requests = recorded(&server).await;
    assert_eq!(
        1,
        requests
            .iter()
            .filter(|request| request.url.path() == "/reading/bookapi/multi-detail/v1/")
            .count()
    );
    assert!(requests
        .iter()
        .all(|request| request.url.path() != "/novel/player/video_detail/v1/"));
    let history = requests
        .iter()
        .find(|request| request.url.path() == "/reading/bookapi/read_progress/list/v1/")
        .expect("history request");
    assert_cloud_version(history, "72232", "7.2.2.32");
    assert_eq!("", query_of(history, "user_is_login"));

    std::env::remove_var("REDFRUIT_API_BASE");
}
