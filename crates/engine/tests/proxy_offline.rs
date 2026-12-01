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
