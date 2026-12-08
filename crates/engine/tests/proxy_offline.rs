// SPDX-License-Identifier: GPL-3.0-only
// Task 6 verification: bounded CENC stream proxy + allowlisted image proxy.
// Every upstream is a local `wiremock`; nothing leaves the machine.

use redfruit_engine::crypto::media_crypto::{aes_ctr_for_test, Prepared, Sample};
use redfruit_engine::local_srv::image_proxy::{
    fetch_image_raw, validate_image_url, Image, ImageCache, CACHE_LIMIT_BYTES,
};
use redfruit_engine::local_srv::stream_proxy::{
    decrypt_window, router as stream_router, StreamSlots, StreamState, CACHE_LIMIT, SLOT_LIMIT,
};
use wiremock::matchers::method;
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

// ---------------------------------------------------------------- media fixture

const KEY: [u8; 16] = [0x55u8; 16];
const IV: [u8; 16] = [0x66u8; 16];

struct Fixture {
    /// Patched clear container header (`ftyp` box).
    header: Vec<u8>,
    /// Clear sample bytes.
    plain: Vec<u8>,
    /// What the CDN serves: clear header + AES-CTR ciphertext.
    upstream: Vec<u8>,
    total: u64,
}

fn fixture() -> Fixture {
    let header = b"\x00\x00\x00\x10ftypisom\x00\x00\x00\x00".to_vec();
    let plain: Vec<u8> = (0..64u8).map(|byte| byte.wrapping_mul(3)).collect();
    let mut cipher = plain.clone();
    aes_ctr_for_test(&KEY, &IV, &mut cipher);
    let mut upstream = header.clone();
    upstream.extend_from_slice(&cipher);
    let total = upstream.len() as u64;
    Fixture {
        header,
        plain,
        upstream,
        total,
    }
}

/// One encrypted sample covering every byte after the clear header.
fn prepared(fixture: &Fixture) -> Prepared {
    Prepared {
        header: fixture.header.clone(),
        samples: vec![Sample {
            start: fixture.header.len() as i64,
            end: fixture.total as i64,
            iv: IV,
            encrypted_offset: 0,
        }],
    }
}

// -------------------------------------------------------------------- upstream

/// A CDN that honours `Range` the way the real one does.
struct RangeServer {
    body: Vec<u8>,
    total: u64,
}

impl Respond for RangeServer {
    fn respond(&self, request: &Request) -> ResponseTemplate {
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
            .insert_header("content-range", format!("bytes {start}-{last}/{}", self.total))
            .set_body_bytes(self.body[start..=last].to_vec())
    }
}

async fn upstream(fixture: &Fixture) -> MockServer {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(RangeServer {
            body: fixture.upstream.clone(),
            total: fixture.total,
        })
        .mount(&server)
        .await;
    server
}

async fn spawn_proxy(slots: StreamSlots) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let _ = axum::serve(listener, stream_router(slots)).await;
    });
    format!("http://{addr}")
}

fn slot(fixture: &Fixture, url: String, backup: Option<String>) -> StreamState {
    StreamState::new(prepared(fixture), Some(KEY), url, backup, fixture.total)
}

// ----------------------------------------------------------------- stream proxy

#[tokio::test]
async fn proxy_head_and_range_return_clear_decrypted_bytes_with_206_content_range() {
    let media = fixture();
    let cdn = upstream(&media).await;
    let slots = StreamSlots::new();
    let token = slots.insert(slot(&media, cdn.uri(), None));
    let base = spawn_proxy(slots).await;
    let client = reqwest::Client::new();
    let url = format!("{base}/stream/{token}");

    // ExoPlayer probes with HEAD before it ever issues a GET.
    let head = client.head(&url).send().await.unwrap();
    assert_eq!(200, head.status().as_u16());
    assert_eq!("bytes", head.headers()["accept-ranges"]);
    assert_eq!(
        media.total.to_string(),
        head.headers()["content-length"].to_str().unwrap()
    );
    assert!(head.bytes().await.unwrap().is_empty());

    // A ranged HEAD reports the window without a body.
    let ranged_head = client
        .head(&url)
        .header("range", "bytes=16-31")
        .send()
        .await
        .unwrap();
    assert_eq!(206, ranged_head.status().as_u16());
    assert_eq!(
        format!("bytes 16-31/{}", media.total),
        ranged_head.headers()["content-range"].to_str().unwrap()
    );
    assert_eq!(
        "16",
        ranged_head.headers()["content-length"].to_str().unwrap()
    );
    assert!(ranged_head.bytes().await.unwrap().is_empty());

    // A ranged GET returns the decrypted sample, never the ciphertext.
    let first = client
        .get(&url)
        .header("range", "bytes=16-31")
        .send()
        .await
        .unwrap();
    assert_eq!(206, first.status().as_u16());
    assert_eq!(
        format!("bytes 16-31/{}", media.total),
        first.headers()["content-range"].to_str().unwrap()
    );
    assert_eq!(&media.plain[0..16], &first.bytes().await.unwrap()[..]);

    // A window in the middle of the sample keeps the AES-CTR counter aligned.
    let middle = client
        .get(&url)
        .header("range", "bytes=32-39")
        .send()
        .await
        .unwrap();
    assert_eq!(206, middle.status().as_u16());
    assert_eq!(&media.plain[16..24], &middle.bytes().await.unwrap()[..]);

    // Offsets below the header length serve the patched clear header.
    let header_bytes = client
        .get(&url)
        .header("range", "bytes=0-15")
        .send()
        .await
        .unwrap();
    assert_eq!(206, header_bytes.status().as_u16());
    assert_eq!(&media.header[..], &header_bytes.bytes().await.unwrap()[..]);

    // No Range header at all: 200 with the whole resource, streamed chunk by chunk.
    let whole = client.get(&url).send().await.unwrap();
    assert_eq!(200, whole.status().as_u16());
    assert_eq!(
        media.total.to_string(),
        whole.headers()["content-length"].to_str().unwrap()
    );
    assert!(whole.headers().get("content-range").is_none());
    let mut expected = media.header.clone();
    expected.extend_from_slice(&media.plain);
    assert_eq!(expected, whole.bytes().await.unwrap().to_vec());

    // The sliding cache never grows past its budget.
    let state = StreamState::new(prepared(&media), Some(KEY), cdn.uri(), None, media.total);
    assert_eq!(CACHE_LIMIT, state.cache_capacity());
    assert!(state.cached_bytes() <= CACHE_LIMIT);
}

#[tokio::test]
async fn proxy_rejects_unsatisfiable_range_with_416() {
    let media = fixture();
    let cdn = upstream(&media).await;
    let slots = StreamSlots::new();
    let token = slots.insert(slot(&media, cdn.uri(), None));
    let base = spawn_proxy(slots).await;
    let client = reqwest::Client::new();

    let response = client
        .get(format!("{base}/stream/{token}"))
        .header("range", "bytes=1000-1010")
        .send()
        .await
        .unwrap();
    assert_eq!(416, response.status().as_u16());
    assert_eq!(
        format!("bytes */{}", media.total),
        response.headers()["content-range"].to_str().unwrap()
    );

    // A malformed range is rejected the same way.
    let malformed = client
        .get(format!("{base}/stream/{token}"))
        .header("range", "bytes=nonsense")
        .send()
        .await
        .unwrap();
    assert_eq!(416, malformed.status().as_u16());
}

/// AVPlayer's first contact with a stream: a 2-byte `Range: bytes=0-1` probe,
/// a mirrored `HEAD`, then a full first window and a mid-file seek. Every
/// window must be decrypted (never ciphertext) with the AES-CTR counter aligned.
#[tokio::test]
async fn avplayer_two_byte_probe_and_seek_sequence() {
    let media = fixture();
    let cdn = upstream(&media).await;
    let slots = StreamSlots::new();
    let token = slots.insert(slot(&media, cdn.uri(), None));
    let base = spawn_proxy(slots).await;
    let client = reqwest::Client::new();
    let url = format!("{base}/stream/{token}");
    let segments = prepared(&media);

    // 1. The 2-byte probe returns the clear header prefix, not ciphertext.
    let probe = client
        .get(&url)
        .header("range", "bytes=0-1")
        .send()
        .await
        .unwrap();
    assert_eq!(206, probe.status().as_u16());
    assert_eq!(
        "video/mp4",
        probe.headers()["content-type"].to_str().unwrap()
    );
    assert_eq!("bytes", probe.headers()["accept-ranges"].to_str().unwrap());
    assert_eq!("2", probe.headers()["content-length"].to_str().unwrap());
    assert_eq!(
        format!("bytes 0-1/{}", media.total),
        probe.headers()["content-range"].to_str().unwrap()
    );
    let probe_body = probe.bytes().await.unwrap();
    assert_eq!(2, probe_body.len());
    assert_eq!(&media.header[..2], &probe_body[..]);

    // 2. The mirrored HEAD reports the same window with an empty body.
    let head = client
        .head(&url)
        .header("range", "bytes=0-1")
        .send()
        .await
        .unwrap();
    assert_eq!(206, head.status().as_u16());
    assert_eq!("2", head.headers()["content-length"].to_str().unwrap());
    assert!(head.bytes().await.unwrap().is_empty());

    // 3a. AVPlayer then asks for 64 KiB; the proxy clamps the window to the
    // media size and the body is byte-identical to an offline decrypt.
    let full = client
        .get(&url)
        .header("range", "bytes=0-65535")
        .send()
        .await
        .unwrap();
    assert_eq!(206, full.status().as_u16());
    assert_eq!(
        format!("bytes 0-{}/{}", media.total - 1, media.total),
        full.headers()["content-range"].to_str().unwrap()
    );
    let expected_full =
        decrypt_window(&media.upstream, 0, media.total as i64, Some(&KEY), &segments).unwrap();
    assert_eq!(expected_full, full.bytes().await.unwrap().to_vec());

    // 3b. A mid-file seek keeps the decrypted window byte-exact.
    let (seek_start, seek_end) = (40i64, 64i64);
    let seek = client
        .get(&url)
        .header("range", format!("bytes={seek_start}-{}", seek_end - 1))
        .send()
        .await
        .unwrap();
    assert_eq!(206, seek.status().as_u16());
    assert_eq!(
        format!("bytes {}-{}/{}", seek_start, seek_end - 1, media.total),
        seek.headers()["content-range"].to_str().unwrap()
    );
    let expected_seek =
        decrypt_window(&media.upstream, seek_start, seek_end, Some(&KEY), &segments).unwrap();
    assert_eq!(expected_seek, seek.bytes().await.unwrap().to_vec());
    // Offsets past the 16-byte clear header map onto the clear sample bytes.
    assert_eq!(&media.plain[24..48], &expected_seek[..]);
}

#[tokio::test]
async fn proxy_fails_over_to_backup_url_when_primary_502() {
    let media = fixture();
    let primary = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(502))
        .mount(&primary)
        .await;
    let backup = upstream(&media).await;

    let slots = StreamSlots::new();
    let token = slots.insert(slot(&media, primary.uri(), Some(backup.uri())));
    let base = spawn_proxy(slots).await;

    let response = reqwest::Client::new()
        .get(format!("{base}/stream/{token}"))
        .header("range", "bytes=16-31")
        .send()
        .await
        .unwrap();
    assert_eq!(206, response.status().as_u16());
    assert_eq!(&media.plain[0..16], &response.bytes().await.unwrap()[..]);

    assert_eq!(1, primary.received_requests().await.unwrap().len());
    assert_eq!(1, backup.received_requests().await.unwrap().len());
    // The CDN headers RemoteVideo.kt relies on are sent on every range.
    let requested = &backup.received_requests().await.unwrap()[0];
    assert_eq!(
        "https://novel.snssdk.com/",
        requested.headers.get("referer").unwrap().to_str().unwrap()
    );
    assert_eq!(
        "identity",
        requested.headers.get("accept-encoding").unwrap().to_str().unwrap()
    );
}

#[tokio::test]
async fn proxy_evicts_old_slots_beyond_max_2() {
    let media = fixture();
    let cdn = upstream(&media).await;
    let slots = StreamSlots::new();
    let first = slots.insert(slot(&media, cdn.uri(), None));
    let second = slots.insert(slot(&media, cdn.uri(), None));
    let third = slots.insert(slot(&media, cdn.uri(), None));

    assert_eq!(SLOT_LIMIT, slots.len());
    assert!(slots.get(&first).is_none());
    assert!(slots.get(&second).is_some());
    assert!(slots.get(&third).is_some());

    let base = spawn_proxy(slots).await;
    let client = reqwest::Client::new();
    let evicted = client
        .get(format!("{base}/stream/{first}"))
        .send()
        .await
        .unwrap();
    assert_eq!(404, evicted.status().as_u16());

    let live = client
        .get(format!("{base}/stream/{third}"))
        .header("range", "bytes=16-31")
        .send()
        .await
        .unwrap();
    assert_eq!(206, live.status().as_u16());
}

#[tokio::test]
async fn proxy_stop_invalidates_token_returns_404() {
    let media = fixture();
    let cdn = upstream(&media).await;
    let slots = StreamSlots::new();
    let token = slots.insert(slot(&media, cdn.uri(), None));
    let base = spawn_proxy(slots.clone()).await;
    let client = reqwest::Client::new();

    let live = client
        .get(format!("{base}/stream/{token}"))
        .header("range", "bytes=16-31")
        .send()
        .await
        .unwrap();
    assert_eq!(206, live.status().as_u16());

    assert!(slots.stop(&token));
    assert!(!slots.stop(&token), "stopping twice reports nothing removed");

    let stopped = client
        .get(format!("{base}/stream/{token}"))
        .send()
        .await
        .unwrap();
    assert_eq!(404, stopped.status().as_u16());
}

// ------------------------------------------------------------------ image proxy

#[tokio::test]
async fn img_proxy_caches_allowlisted_host_and_rejects_ssrf_hosts() {
    for allowed in [
        "https://p3.byteimg.com/cover.jpg",
        "https://p9.byteimg.com/expire/1.webp",
        "https://novel.snssdk.com/a.png",
        "https://api5-normal-sinfonlineb.fqnovel.com/a.png",
        // Catalog covers live on the picture CDN, not the API host.
        "https://p3-reading-sign.fqnovelpic.com/novel-pic/abc~tplv-x.image",
        "https://p1.toutiaoimg.com/img/a.heic",
    ] {
        assert!(validate_image_url(allowed).is_ok(), "{allowed} must pass");
    }
    for rejected in [
        "http://p3.byteimg.com/cover.jpg",
        "file:///etc/passwd",
        "https://127.0.0.1/cover.jpg",
        "https://10.0.0.1/cover.jpg",
        "https://localhost/cover.jpg",
        "https://user:pass@p3.byteimg.com/cover.jpg",
        "https://evil.example/cover.jpg",
        "https://byteimg.com.evil.example/cover.jpg",
        "https://byteimg.com/cover.jpg",
    ] {
        assert!(
            validate_image_url(rejected).is_err(),
            "{rejected} must be rejected"
        );
    }

    let dir = tempfile::tempdir().unwrap();
    let cache = ImageCache::new(dir.path());
    assert_eq!(CACHE_LIMIT_BYTES, cache.capacity());
    let url = "https://p3.byteimg.com/cover.jpg";
    assert!(cache.get(url).await.is_none());

    let image = Image {
        bytes: vec![7, 8, 9, 10],
        content_type: "image/jpeg".to_string(),
    };
    cache.put(url, &image).await.unwrap();
    assert!(dir
        .path()
        .join(format!("{}.bin", ImageCache::key(url)))
        .exists());
    assert_eq!(Some(image), cache.get(url).await);
    assert_eq!(4, cache.total_bytes().await);

    // The disk cache is an LRU: a tiny budget evicts the oldest entry.
    let small = tempfile::tempdir().unwrap();
    let lru = ImageCache::with_capacity(small.path(), 8);
    let urls = [
        "https://p3.byteimg.com/a.png",
        "https://p3.byteimg.com/b.png",
        "https://p3.byteimg.com/c.png",
    ];
    for (index, url) in urls.iter().enumerate() {
        lru.put(
            url,
            &Image {
                bytes: vec![index as u8; 4],
                content_type: "image/png".to_string(),
            },
        )
        .await
        .unwrap();
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert!(
        lru.total_bytes().await <= 8,
        "the LRU must stay inside its budget"
    );
    assert!(lru.get(urls[2]).await.is_some(), "newest entry is kept");
    assert!(lru.get(urls[0]).await.is_none(), "oldest entry is evicted");
}

/// The two signed-CDN shapes the catalog returns for the same cover (plan
/// §4.2.1): only the ephemeral `x-expires`/`x-signature` values rotate, so both
/// URLs must land on one cache entry instead of re-downloading every time.
#[tokio::test]
async fn img_cache_deduplicates_signed_cdn_urls_with_different_signatures() {
    let first = "https://p3-reading-sign.fqnovelpic.com/novel-pic/abc~tplv-x.image?lk3s=eea88882&x-expires=1801335514&x-signature=aaa111bbb";
    let second = "https://p3-reading-sign.fqnovelpic.com/novel-pic/abc~tplv-x.image?lk3s=eea88882&x-expires=1802335514&x-signature=ccc222ddd";
    assert_eq!(
        ImageCache::key(first),
        ImageCache::key(second),
        "rotating signature params must not change the cache key"
    );

    // A URL without any ephemeral param normalizes to the same key as its
    // signed variant — same resource, one cache entry.
    let plain = "https://p3-reading-sign.fqnovelpic.com/novel-pic/abc~tplv-x.image";
    assert_eq!(ImageCache::key(plain), ImageCache::key(first));

    // But a different resource still gets a different key.
    assert_ne!(
        ImageCache::key("https://p3-reading-sign.fqnovelpic.com/novel-pic/other~tplv-x.image"),
        ImageCache::key(first)
    );

    // And the cache round-trips through the rotated signature: write via one
    // URL, read back via the other.
    let dir = tempfile::tempdir().unwrap();
    let cache = ImageCache::new(dir.path());
    let image = Image {
        bytes: vec![1, 2, 3],
        content_type: "image/heic".to_string(),
    };
    cache.put(first, &image).await.unwrap();
    assert_eq!(Some(image), cache.get(second).await);
}

// ------------------------------------------------------------------ fetch rules

#[test]
fn stream_proxy_decrypts_window() {
    let iv = [0x66u8; 16];
    let plaintext: Vec<u8> = (0..128u8).collect();
    let mut full = plaintext.clone();
    aes_ctr_for_test(&KEY, &iv, &mut full);
    let prepared = Prepared {
        header: Vec::new(),
        samples: vec![Sample {
            start: 0,
            end: 128,
            iv,
            encrypted_offset: 0,
        }],
    };
    let out = decrypt_window(&full, 16, 48, Some(&KEY), &prepared).unwrap();
    assert_eq!(&plaintext[16..48], &out[..]);
}

#[tokio::test]
async fn image_proxy_allows_image_and_rejects_html() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_bytes(vec![1u8, 2, 3])
                .insert_header("content-type", "image/png"),
        )
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let url = reqwest::Url::parse(&format!("{}/ok.png", server.uri())).unwrap();
    let image = fetch_image_raw(&client, &url, "https://ref.test")
        .await
        .unwrap();
    assert_eq!(vec![1, 2, 3], image.bytes);
    assert_eq!("image/png", image.content_type);

    let html_server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string("<html></html>")
                .insert_header("content-type", "text/html"),
        )
        .mount(&html_server)
        .await;
    let html = reqwest::Url::parse(&html_server.uri()).unwrap();
    assert!(fetch_image_raw(&client, &html, "").await.is_err());
}

#[tokio::test]
async fn image_proxy_rejects_bodies_over_the_4mb_cap() {
    let server = MockServer::start().await;
    let big = vec![0u8; 4 * 1024 * 1024 + 16];
    Mock::given(method("GET"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_bytes(big)
                .insert_header("content-type", "image/png"),
        )
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let url = reqwest::Url::parse(&format!("{}/big.png", server.uri())).unwrap();
    assert!(fetch_image_raw(&client, &url, "").await.is_err());
}

// ------------------------------------------------------------ on-disk video cache

use redfruit_engine::local_srv::video_cache::{
    CachedVideoMeta, VideoCache, VIDEO_CACHE_LIMIT_BYTES,
};
use std::time::{Duration, SystemTime};

/// Write one complete episode through the progressive writer.
async fn write_video(cache: &VideoCache, key: &str, seed: u8, len: usize) {
    let (mut writer, backing) = cache.begin_write(key).await.unwrap();
    writer.write_chunk(&vec![seed; len]).unwrap();
    assert_eq!(backing.ready_bytes(), len as u64);
    let meta = CachedVideoMeta {
        video_id: key.to_string(),
        total: len as u64,
        quality: "1080p".into(),
    };
    writer.finish(&meta).await.unwrap();
}

/// Force a deterministic mtime so LRU eviction order is reproducible.
fn set_mtime(path: &std::path::Path, at: SystemTime) {
    let file = std::fs::OpenOptions::new().write(true).open(path).unwrap();
    file.set_modified(at).unwrap();
}

fn epoch_at(secs: u64) -> SystemTime {
    SystemTime::UNIX_EPOCH + Duration::from_secs(secs)
}

#[tokio::test]
async fn video_cache_writes_finalizes_opens_and_trims_lru() {
    let dir = tempfile::tempdir().unwrap();
    let cache = VideoCache::with_capacity(dir.path(), VIDEO_CACHE_LIMIT_BYTES);
    let key = VideoCache::key("episode-1", 720, false, 1280);

    // Progressive write: `ready_bytes` advances monotonically and `read_at`
    // serves exact bytes even mid-write.
    let chunk_a: Vec<u8> = (0..1024usize).map(|i| (i % 251) as u8).collect();
    let chunk_b: Vec<u8> = (0..2048usize).map(|i| ((i + 7) % 253) as u8).collect();
    let (mut writer, backing) = cache.begin_write(&key).await.unwrap();

    writer.write_chunk(&chunk_a).unwrap();
    assert_eq!(backing.ready_bytes(), 1024);
    assert_eq!(backing.read_at(0, 256).await.unwrap(), chunk_a[..256]);
    assert_eq!(backing.read_at(500, 300).await.unwrap(), chunk_a[500..800]);

    writer.write_chunk(&chunk_b).unwrap();
    assert!(backing.ready_bytes() > 1024);
    assert_eq!(backing.ready_bytes(), 3072);
    let mut straddle = chunk_a[1020..].to_vec();
    straddle.extend_from_slice(&chunk_b[..4]);
    assert_eq!(backing.read_at(1020, 8).await.unwrap(), straddle);
    assert_eq!(writer.written(), 3072);

    let meta = CachedVideoMeta {
        video_id: "episode-1".into(),
        total: 3072,
        quality: "720p".into(),
    };
    writer.finish(&meta).await.unwrap();

    // Finalization artifacts: data + sidecar only, no partial files left.
    assert!(!dir.path().join(format!("{key}.part")).exists());
    assert!(!dir.path().join(format!("{key}.meta.tmp")).exists());
    assert!(dir.path().join(format!("{key}.mp4")).exists());
    assert!(dir.path().join(format!("{key}.meta")).exists());

    // Round trip through `open_complete`.
    let (disk, loaded) = cache.open_complete(&key).await.expect("complete episode");
    assert_eq!(loaded, meta);
    assert_eq!(disk.ready_bytes(), 3072);
    let mut all = chunk_a.clone();
    all.extend_from_slice(&chunk_b);
    assert_eq!(disk.read_at(0, 3072).await.unwrap(), all);
    // Reads past the finalized length fail instead of returning zeros.
    assert!(disk.read_at(3000, 100).await.is_err());

    // LRU eviction under a small budget: `finish` trims, evicting the oldest
    // episode. Distinct mtimes keep the order deterministic.
    let lru_dir = tempfile::tempdir().unwrap();
    let lru = VideoCache::with_capacity(lru_dir.path(), 2048);
    let old = VideoCache::key("old", 1, false, 1);
    let mid = VideoCache::key("mid", 1, false, 1);
    let new = VideoCache::key("new", 1, false, 1);

    write_video(&lru, &old, 1, 1024).await;
    set_mtime(&lru_dir.path().join(format!("{old}.mp4")), epoch_at(1000));
    write_video(&lru, &mid, 2, 1024).await;
    set_mtime(&lru_dir.path().join(format!("{mid}.mp4")), epoch_at(2000));
    // Third write exceeds the 2048 budget inside `finish`; `old` (mtime 1000)
    // is the LRU victim while the freshly written key is preserved.
    write_video(&lru, &new, 3, 1024).await;
    set_mtime(&lru_dir.path().join(format!("{new}.mp4")), epoch_at(3000));
    assert!(!lru_dir.path().join(format!("{old}.mp4")).exists());
    assert!(!lru_dir.path().join(format!("{old}.meta")).exists());
    assert!(lru.open_complete(&mid).await.is_some());
    assert!(lru.open_complete(&new).await.is_some());

    // `keep_key` protection: `keeper` is the oldest entry but is explicitly
    // preserved, so `filler` and then `mid` are evicted instead.
    let keeper_mp4 = lru_dir.path().join("keeper.mp4");
    tokio::fs::write(&keeper_mp4, vec![0u8; 1024]).await.unwrap();
    tokio::fs::write(lru_dir.path().join("keeper.meta"), b"{}")
        .await
        .unwrap();
    set_mtime(&keeper_mp4, epoch_at(500));
    let filler_mp4 = lru_dir.path().join("filler.mp4");
    tokio::fs::write(&filler_mp4, vec![0u8; 1024]).await.unwrap();
    tokio::fs::write(lru_dir.path().join("filler.meta"), b"{}")
        .await
        .unwrap();
    set_mtime(&filler_mp4, epoch_at(600));
    lru.trim_preserving(Some("keeper")).await;
    assert!(keeper_mp4.exists());
    assert!(!filler_mp4.exists());
    assert!(!lru_dir.path().join(format!("{mid}.mp4")).exists());
    assert!(lru_dir.path().join(format!("{new}.mp4")).exists());

    // Budget accounting: two 1024-byte episodes remain, and `clear` frees it all.
    assert_eq!(lru.total_bytes().await, 2048);
    assert_eq!(lru.clear().await, 2048);
    assert_eq!(lru.total_bytes().await, 0);
    assert!(lru.open_complete(&new).await.is_none());
    assert!(lru.open_complete("keeper").await.is_none());
}

/// A replayed (opened) episode must become recently used again: `open_complete`
/// bumps the file's mtime, so eviction orders by last ACCESS, not last write —
/// a replayed old episode survives while the idle never-read one is evicted.
#[tokio::test]
async fn video_cache_open_bumps_mtime_so_replayed_episodes_survive_lru() {
    let dir = tempfile::tempdir().unwrap();
    let lru = VideoCache::with_capacity(dir.path(), 2048);
    let older = VideoCache::key("older", 1, false, 1);
    let idle = VideoCache::key("idle", 1, false, 1);

    write_video(&lru, &older, 1, 1024).await;
    set_mtime(&dir.path().join(format!("{older}.mp4")), epoch_at(1000));
    write_video(&lru, &idle, 2, 1024).await;
    set_mtime(&dir.path().join(format!("{idle}.mp4")), epoch_at(2000));

    // Replay the older episode: the successful open must touch its mtime.
    let (disk, meta) = lru.open_complete(&older).await.expect("complete episode");
    assert_eq!(1024, meta.total);
    assert_eq!(256, disk.read_at(0, 256).await.unwrap().len());
    let opened_at = std::fs::metadata(dir.path().join(format!("{older}.mp4")))
        .unwrap()
        .modified()
        .unwrap();
    assert!(
        opened_at > epoch_at(2000),
        "open_complete must bump the cached file's mtime past the idle one"
    );

    // A third finalized episode exceeds the 2048-byte budget: the never-read
    // `idle` (mtime 2000) is the LRU victim while the replayed `older` survives.
    write_video(&lru, VideoCache::key("new", 1, false, 1).as_str(), 3, 1024).await;
    let fresh = VideoCache::key("new", 1, false, 1);
    assert!(dir.path().join(format!("{older}.mp4")).exists());
    assert!(dir.path().join(format!("{fresh}.mp4")).exists());
    assert!(
        !dir.path().join(format!("{idle}.mp4")).exists(),
        "the never-read episode is evicted before the replayed one"
    );
}

#[tokio::test]
async fn video_cache_recovers_from_corrupt_meta_and_cleans_orphaned_parts() {
    let dir = tempfile::tempdir().unwrap();
    let cache = VideoCache::new(dir.path());

    let good = VideoCache::key("good", 1080, true, 1920);
    write_video(&cache, &good, 1, 4096).await;
    assert!(cache.open_complete(&good).await.is_some());

    // Truncated `.mp4`: length mismatch invalidates the pair and deletes it.
    let truncated = VideoCache::key("truncated", 1080, true, 1920);
    write_video(&cache, &truncated, 2, 4096).await;
    let mp4 = dir.path().join(format!("{truncated}.mp4"));
    let meta = dir.path().join(format!("{truncated}.meta"));
    let file = std::fs::OpenOptions::new().write(true).open(&mp4).unwrap();
    file.set_len(100).unwrap();
    assert!(cache.open_complete(&truncated).await.is_none());
    assert!(!mp4.exists());
    assert!(!meta.exists());

    // Corrupt `.meta` JSON: same recovery path.
    let corrupt = VideoCache::key("corrupt", 1080, true, 1920);
    write_video(&cache, &corrupt, 3, 4096).await;
    let mp4 = dir.path().join(format!("{corrupt}.mp4"));
    let meta = dir.path().join(format!("{corrupt}.meta"));
    tokio::fs::write(&meta, b"{ not json").await.unwrap();
    assert!(cache.open_complete(&corrupt).await.is_none());
    assert!(!mp4.exists());
    assert!(!meta.exists());

    // `total == 0` metadata is treated as corrupt as well.
    let zero = VideoCache::key("zero", 1080, true, 1920);
    write_video(&cache, &zero, 4, 4096).await;
    let meta = dir.path().join(format!("{zero}.meta"));
    tokio::fs::write(
        &meta,
        br#"{"video_id":"zero","total":0,"quality":"1080p"}"#,
    )
    .await
    .unwrap();
    assert!(cache.open_complete(&zero).await.is_none());
    assert!(!dir.path().join(format!("{zero}.mp4")).exists());
    assert!(!meta.exists());

    // Orphaned `.part` / `.tmp` artifacts are swept; valid pairs survive.
    tokio::fs::write(dir.path().join("leftover.part"), b"partial")
        .await
        .unwrap();
    tokio::fs::write(dir.path().join("leftover.meta.tmp"), b"stale")
        .await
        .unwrap();
    cache.cleanup_orphaned_parts().await;
    assert!(!dir.path().join("leftover.part").exists());
    assert!(!dir.path().join("leftover.meta.tmp").exists());
    assert!(dir.path().join(format!("{good}.mp4")).exists());
    assert!(dir.path().join(format!("{good}.meta")).exists());
    assert!(cache.open_complete(&good).await.is_some());
}

// ------------------------------------------------------- disk-backed serving

#[tokio::test]
async fn stream_proxy_serves_complete_disk_cache_with_zero_upstream_hits() {
    let media = fixture();
    let dir = tempfile::tempdir().unwrap();
    let cache = VideoCache::new(dir.path());
    let key = VideoCache::key("disk-only", 720, false, 1280);

    // A completed episode: the fully decrypted MP4 (clear header + samples).
    let mut decrypted = media.header.clone();
    decrypted.extend_from_slice(&media.plain);
    let (mut writer, _) = cache.begin_write(&key).await.unwrap();
    writer.write_chunk(&decrypted).unwrap();
    writer
        .finish(&CachedVideoMeta {
            video_id: "disk-only".into(),
            total: media.total,
            quality: "720p".into(),
        })
        .await
        .unwrap();
    let (disk, meta) = cache.open_complete(&key).await.expect("complete episode");
    assert_eq!(meta.total, media.total);
    assert_eq!(disk.ready_bytes(), media.total);

    // No upstream server is started at all: any upstream hit would fail the
    // request instead of silently passing the test.
    let state = StreamState::from_disk_cache(disk, media.total);
    let slots = StreamSlots::new();
    let token = slots.insert(state.clone());
    let base = spawn_proxy(slots).await;
    let client = reqwest::Client::new();
    let url = format!("{base}/stream/{token}");

    // HEAD answers from metadata alone.
    let head = client.head(&url).send().await.unwrap();
    assert_eq!(200, head.status().as_u16());
    assert_eq!("bytes", head.headers()["accept-ranges"]);
    assert_eq!(
        media.total.to_string(),
        head.headers()["content-length"].to_str().unwrap()
    );
    assert!(head.bytes().await.unwrap().is_empty());

    // A ranged GET serves decrypted bytes straight off disk.
    let ranged = client
        .get(&url)
        .header("range", "bytes=16-31")
        .send()
        .await
        .unwrap();
    assert_eq!(206, ranged.status().as_u16());
    assert_eq!(
        format!("bytes 16-31/{}", media.total),
        ranged.headers()["content-range"].to_str().unwrap()
    );
    assert_eq!(&media.plain[0..16], &ranged.bytes().await.unwrap()[..]);

    // A full GET streams the whole decrypted file.
    let whole = client.get(&url).send().await.unwrap();
    assert_eq!(200, whole.status().as_u16());
    assert_eq!(decrypted, whole.bytes().await.unwrap().to_vec());

    // Unsatisfiable ranges still get the standard 416 with the disk length.
    let not_satisfiable = client
        .get(&url)
        .header("range", "bytes=1000-1010")
        .send()
        .await
        .unwrap();
    assert_eq!(416, not_satisfiable.status().as_u16());
    assert_eq!(
        format!("bytes */{}", media.total),
        not_satisfiable.headers()["content-range"].to_str().unwrap()
    );

    // Disk serving never populates the RAM sliding cache.
    assert_eq!(0, state.cached_bytes());
}

#[tokio::test]
async fn stream_proxy_serves_hybrid_disk_prefix_and_upstream_encrypted_tail() {
    let media = fixture();
    let dir = tempfile::tempdir().unwrap();
    let cache = VideoCache::new(dir.path());
    let key = VideoCache::key("hybrid", 720, false, 1280);

    // Mid-preload: only the first half of the *decrypted* stream is on disk
    // (clear header + first 32 samples); the rest lives only on the CDN as
    // AES-CTR ciphertext.
    let ready = media.header.len() + media.plain.len() / 2;
    let mut prefix = media.header.clone();
    prefix.extend_from_slice(&media.plain[..ready - media.header.len()]);
    let (mut writer, disk) = cache.begin_write(&key).await.unwrap();
    writer.write_chunk(&prefix).unwrap();
    assert_eq!(disk.ready_bytes(), ready as u64);

    let cdn = upstream(&media).await;
    let slots = StreamSlots::new();
    let token = slots.insert(StreamState::with_disk_backing(
        prepared(&media),
        Some(KEY),
        cdn.uri(),
        None,
        media.total,
        reqwest::Client::new(),
        disk,
    ));
    let base = spawn_proxy(slots).await;
    let client = reqwest::Client::new();
    let url = format!("{base}/stream/{token}");

    // A range fully inside `ready_bytes` is served from disk; the CDN is
    // never touched.
    let disk_range = client
        .get(&url)
        .header("range", "bytes=16-31")
        .send()
        .await
        .unwrap();
    assert_eq!(206, disk_range.status().as_u16());
    assert_eq!(&media.plain[0..16], &disk_range.bytes().await.unwrap()[..]);
    let hits = cdn.received_requests().await.expect("recorded requests");
    assert!(hits.is_empty(), "disk-only range must not hit the CDN");

    // A range straddling `ready_bytes` combines the disk prefix with the
    // decrypted upstream tail, byte-for-byte identical to the plaintext.
    let straddle = client
        .get(&url)
        .header("range", "bytes=44-55")
        .send()
        .await
        .unwrap();
    assert_eq!(206, straddle.status().as_u16());
    assert_eq!(
        format!("bytes 44-55/{}", media.total),
        straddle.headers()["content-range"].to_str().unwrap()
    );
    assert_eq!(&media.plain[28..40], &straddle.bytes().await.unwrap()[..]);

    // Exactly one CDN fetch covered the missing tail `[48, 56)`.
    let hits = cdn.received_requests().await.expect("recorded requests");
    assert_eq!(1, hits.len());
    let range_header = hits[0]
        .headers
        .get("range")
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default()
        .to_string();
    assert_eq!("bytes=48-55", range_header);
}
