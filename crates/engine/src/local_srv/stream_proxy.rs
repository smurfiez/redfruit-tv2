// SPDX-License-Identifier: GPL-3.0-only
// Localhost CENC stream proxy: `/stream/{token}` served from a bounded 3 MiB
// sliding cache, optionally fronted by a disk-backed decrypted prefix
// (`DiskBacking`) that falls back to upstream range decryption.
// Port of RemoteVideo.kt (hongguoTV commit 101dc55): CDN `Referer` /
// `Accept-Encoding: identity` headers, sub-4 MiB range chunks, transient
// 5xx/network failover to the rendition backup URL and on-the-fly AES-CTR
// sample decryption. GPL-3.0-only.

use crate::crypto::media_crypto::{cipher_for_key, decrypt, decrypt_into, Prepared};
use crate::crypto::VIDEO_UA;
use crate::error::EngineError;
use crate::local_srv::video_cache::DiskBacking;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, HeaderValue, Method, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use bytes::{Bytes, BytesMut};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

/// Referer the playback CDN signs ranges against (`RemoteVideo.newCall`).
pub const STREAM_REFERER: &str = "https://novel.snssdk.com/";
/// One active plus one prewarmed rendition may be reachable at a time.
pub const SLOT_LIMIT: usize = 2;
/// Hard ceiling for a slot's decrypted sliding cache (32-bit Android 7 budget).
pub const CACHE_LIMIT: usize = 3 * 1024 * 1024;
/// Read size per upstream range (`RemoteVideo` requires `end - start < 8 MiB`).
pub const RANGE_CHUNK: usize = 512 * 1024;

// ------------------------------------------------------------------ byte cache

#[derive(Debug)]
struct CacheBlock {
    start: u64,
    /// Zero-copy slice of a decrypted window's `Bytes`; storing a slice never
    /// copies the chunk again (P3-7c).
    data: Bytes,
}

/// FIFO sliding window over the decrypted byte stream.
///
/// Playback advances forward, so the newest blocks are appended at the back and
/// the oldest are evicted from the front once [`CACHE_LIMIT`] is exceeded. A
/// block larger than the whole budget is never retained, which keeps the
/// resident set bounded even for a `Range: bytes=0-` probe.
#[derive(Debug)]
struct BoundedCache {
    blocks: VecDeque<CacheBlock>,
    bytes: usize,
    capacity: usize,
}

impl BoundedCache {
    fn new(capacity: usize) -> Self {
        Self {
            blocks: VecDeque::new(),
            bytes: 0,
            capacity,
        }
    }

    fn lookup(&self, start: u64, want: usize) -> Option<Bytes> {
        for block in &self.blocks {
            let block_end = block.start + block.data.len() as u64;
            if start >= block.start && start + want as u64 <= block_end {
                let offset = (start - block.start) as usize;
                return Some(block.data.slice(offset..offset + want));
            }
        }
        None
    }

    fn store(&mut self, start: u64, data: Bytes) {
        if data.is_empty() || data.len() > self.capacity {
            return;
        }
        let len = data.len();
        self.blocks.push_back(CacheBlock { start, data });
        self.bytes += len;
        while self.bytes > self.capacity {
            match self.blocks.pop_front() {
                Some(evicted) => self.bytes -= evicted.data.len(),
                None => {
                    self.bytes = 0;
                    break;
                }
            }
        }
    }
}

// ------------------------------------------------------------------ slot state

/// Everything needed to serve one rendition without holding it in memory.
///
/// The media itself stays upstream: only the patched clear header plus a
/// [`CACHE_LIMIT`]-bounded window of decrypted samples is resident. A slot may
/// additionally carry an optional [`DiskBacking`] whose readable prefix
/// (`ready_bytes`) is served straight from disk, so an in-progress preload
/// (or a fully cached episode) feeds playback without re-fetching bytes the
/// preloader already stored.
#[derive(Clone)]
pub struct StreamState {
    prepared: Arc<Prepared>,
    key: Option<Arc<[u8; 16]>>,
    /// Key schedule expanded once per slot instead of once per encrypted
    /// region (P3-7b); always `Some` exactly when `key` is.
    cipher: Option<Arc<aes::Aes128>>,
    url: Arc<str>,
    backup_url: Option<Arc<str>>,
    total: u64,
    cache: Arc<Mutex<BoundedCache>>,
    /// `None` only for disk-only slots, which never talk upstream.
    client: Option<reqwest::Client>,
    disk: Option<DiskBacking>,
}

impl StreamState {
    /// Build a slot for one rendition.
    ///
    /// `total` is the upstream resource length taken from `Content-Range`. For
    /// an encrypted rendition `prepared.header` is the patched clear header; for
    /// a clear one it is the container header only (the samples stream straight
    /// from upstream), so it must never be the whole file.
    pub fn new(
        prepared: Prepared,
        key: Option<[u8; 16]>,
        url: String,
        backup_url: Option<String>,
        total: u64,
    ) -> Self {
        Self::with_client(prepared, key, url, backup_url, total, default_client())
    }

    /// Same as [`StreamState::new`] but with a caller-supplied upstream client.
    pub fn with_client(
        prepared: Prepared,
        key: Option<[u8; 16]>,
        url: String,
        backup_url: Option<String>,
        total: u64,
        client: reqwest::Client,
    ) -> Self {
        Self {
            prepared: Arc::new(prepared),
            key: key.map(Arc::new),
            cipher: key.map(|bytes| Arc::new(cipher_for_key(&bytes))),
            url: Arc::from(url),
            backup_url: backup_url.map(Arc::from),
            total,
            cache: Arc::new(Mutex::new(BoundedCache::new(CACHE_LIMIT))),
            client: Some(client),
            disk: None,
        }
    }

    /// A slot backed by an in-progress disk preload that seamlessly falls back
    /// to upstream range decryption past `disk.ready_bytes()`.
    pub fn with_disk_backing(
        prepared: Prepared,
        key: Option<[u8; 16]>,
        url: String,
        backup_url: Option<String>,
        total: u64,
        client: reqwest::Client,
        disk: DiskBacking,
    ) -> Self {
        Self {
            prepared: Arc::new(prepared),
            key: key.map(Arc::new),
            cipher: key.map(|bytes| Arc::new(cipher_for_key(&bytes))),
            url: Arc::from(url),
            backup_url: backup_url.map(Arc::from),
            total,
            cache: Arc::new(Mutex::new(BoundedCache::new(CACHE_LIMIT))),
            client: Some(client),
            disk: Some(disk),
        }
    }

    /// A slot backed entirely by a completed decrypted MP4 on disk.
    /// Never touches upstream or populates the RAM sliding cache.
    pub fn from_disk_cache(disk: DiskBacking, total: u64) -> Self {
        Self {
            // The file on disk is already fully decrypted, so it carries its
            // own clear header; no upstream metadata is needed to serve it.
            prepared: Arc::new(Prepared {
                header: Vec::new(),
                samples: Vec::new(),
            }),
            key: None,
            cipher: None,
            url: Arc::from(""),
            backup_url: None,
            total,
            cache: Arc::new(Mutex::new(BoundedCache::new(CACHE_LIMIT))),
            // A disk-only slot has no upstream to talk to (`url` is empty), so it
            // carries no client at all instead of building a throwaway TLS one.
            client: None,
            disk: Some(disk),
        }
    }

    /// Upstream resource length in bytes.
    pub fn total(&self) -> u64 {
        self.total
    }

    /// Patched clear header held by this slot.
    pub fn prepared(&self) -> &Prepared {
        &self.prepared
    }

    /// Decrypted bytes currently resident (always `<= cache_capacity`).
    pub fn cached_bytes(&self) -> usize {
        self.cache.lock().map(|cache| cache.bytes).unwrap_or(0)
    }

    /// Upper bound of [`StreamState::cached_bytes`].
    pub fn cache_capacity(&self) -> usize {
        self.cache
            .lock()
            .map(|cache| cache.capacity)
            .unwrap_or(CACHE_LIMIT)
    }

    // --------------------------------------------------------------- serving

    /// Materialise `want` clear bytes starting at absolute offset `start`.
    ///
    /// Returns one `Bytes` backed by a single `BytesMut` allocation: decrypted
    /// chunks land in it in place and the sliding cache holds zero-copy slices
    /// of it (P3-7c), so a cold chunk costs one copy (the immutable upstream
    /// `Bytes` into the mutable buffer) instead of six.
    async fn read_window(&self, start: u64, want: usize) -> Result<Bytes, EngineError> {
        let end = start.saturating_add(want as u64);
        let mut out = BytesMut::with_capacity(want);
        let mut position = start;
        let header_len = self.prepared.header.len() as u64;
        // `(absolute start, from, to)` of each freshly decrypted chunk inside
        // `out`; stored into the cache once `out` is frozen.
        let mut store_slices: Vec<(u64, usize, usize)> = Vec::new();

        // Disk first: the readable prefix is served straight from the cache
        // file without touching the RAM sliding cache or upstream. A disk
        // I/O error only breaks disk-only slots; a slot with an upstream URL
        // recovers through the header + range fetch below.
        if let Some(disk) = &self.disk {
            let ready = disk.ready_bytes();
            if position < ready {
                let stop = end.min(ready);
                let len = (stop - position) as usize;
                match disk.read_at(position, len).await {
                    Ok(bytes) => {
                        out.extend_from_slice(&bytes);
                        position += bytes.len() as u64;
                    }
                    Err(err) if self.url.is_empty() => return Err(err),
                    Err(_) => {}
                }
            }
        }

        if position < header_len {
            // Offsets below the prepared header length always serve the patched
            // clear header, exactly like `MediaCrypto.decrypt` does.
            let stop = end.min(header_len);
            out.extend_from_slice(&self.prepared.header[position as usize..stop as usize]);
            position = stop;
        }
        while position < end {
            let remaining = (end - position) as usize;
            if let Some(hit) = self.cache_lookup(position, remaining) {
                position += hit.len() as u64;
                out.extend_from_slice(&hit);
                continue;
            }
            let take = remaining.min(RANGE_CHUNK);
            let last = position + take as u64 - 1;
            if self.url.is_empty() {
                return Err(EngineError::Http("cached stream truncated".into()));
            }
            let raw = self.fetch_range(position, last).await?;
            let used = raw.len().min(take);
            if used == 0 {
                return Err(EngineError::Http("upstream returned an empty range".into()));
            }
            let from = out.len();
            out.extend_from_slice(&raw[..used]);
            // Always call: the header splice applies even without a key.
            decrypt_into(
                &mut out[from..],
                position as i64,
                self.key.as_deref(),
                &self.prepared,
                self.cipher.as_deref(),
            )?;
            store_slices.push((position, from, from + used));
            position += used as u64;
        }
        let bytes = out.freeze();
        for (chunk_start, from, to) in store_slices {
            self.cache_store(chunk_start, bytes.slice(from..to));
        }
        Ok(bytes)
    }

    fn cache_lookup(&self, start: u64, want: usize) -> Option<Bytes> {
        self.cache.lock().ok()?.lookup(start, want)
    }

    fn cache_store(&self, start: u64, data: Bytes) {
        if let Ok(mut cache) = self.cache.lock() {
            cache.store(start, data);
        }
    }

    // -------------------------------------------------------------- upstream

    /// Fetch and decrypt one upstream chunk `[start, start + take)` without
    /// touching the in-memory sliding cache. Reuses CDN headers and backup failover.
    pub async fn fetch_and_decrypt_chunk(
        &self,
        start: u64,
        take: usize,
    ) -> Result<Vec<u8>, EngineError> {
        let raw = self.fetch_range(start, start + take as u64 - 1).await?;
        // One copy out of the immutable upstream `Bytes`, then decrypt in
        // place; the caller gets an owned `Vec` for the disk preloader. The
        // call is unconditional: the header splice applies even without a key.
        let mut clear = raw.to_vec();
        decrypt_into(
            &mut clear,
            start as i64,
            self.key.as_deref(),
            &self.prepared,
            self.cipher.as_deref(),
        )?;
        let used = clear.len().min(take);
        if used == 0 {
            return Err(EngineError::Http("upstream returned an empty range".into()));
        }
        clear.truncate(used);
        Ok(clear)
    }

    /// Fetch `start..=end_inclusive`, transparently failing over to the backup
    /// rendition when the primary answers 5xx or the network dies.
    async fn fetch_range(&self, start: u64, end_inclusive: u64) -> Result<Bytes, EngineError> {
        match self.fetch_from(&self.url, start, end_inclusive).await {
            Ok(bytes) => Ok(bytes),
            Err(error) if retryable(&error) => match self.backup_url.as_deref() {
                Some(backup) if backup != &*self.url => {
                    self.fetch_from(backup, start, end_inclusive).await
                }
                _ => Err(error),
            },
            Err(error) => Err(error),
        }
    }

    async fn fetch_from(
        &self,
        url: &str,
        start: u64,
        end_inclusive: u64,
    ) -> Result<Bytes, EngineError> {
        let expected = end_inclusive - start + 1;
        // Unreachable for disk-only slots: `read_window` refuses to fetch when
        // `url` is empty, and that is the only way to get a `None` client.
        let Some(client) = self.client.as_ref() else {
            return Err(EngineError::Http(
                "stream slot has no upstream client".into(),
            ));
        };
        let response = client
            .get(url)
            .header(header::REFERER, STREAM_REFERER)
            .header(header::ACCEPT_ENCODING, "identity")
            .header(header::USER_AGENT, VIDEO_UA)
            .header(header::RANGE, format!("bytes={start}-{end_inclusive}"))
            .send()
            .await
            .map_err(|error| EngineError::TransientNetwork(error.to_string()))?;
        let status = response.status();
        if status == StatusCode::PARTIAL_CONTENT {
            verify_content_range(response.headers(), start, end_inclusive, self.total)?;
        } else if status == StatusCode::OK {
            // Only a whole-resource answer can satisfy a request for everything.
            if !(start == 0 && expected >= self.total) {
                return Err(EngineError::Http("upstream ignored the byte range".into()));
            }
        } else {
            return Err(EngineError::UpstreamRejected {
                code: status.as_u16() as i32,
            });
        }
        if let Some(length) = response.content_length() {
            if length != expected {
                return Err(EngineError::Http(
                    "upstream range length does not match the request".into(),
                ));
            }
        }
        let body = response
            .bytes()
            .await
            .map_err(|error| EngineError::TransientNetwork(error.to_string()))?;
        if body.len() as u64 != expected {
            return Err(EngineError::Http(
                "upstream range body is truncated".into(),
            ));
        }
        Ok(body)
    }
}

fn default_client() -> reqwest::Client {
    reqwest::Client::builder()
        .build()
        .unwrap_or_default()
}

/// Shared retryability policy: a transport blip or a 5xx is worth another
/// attempt, everything else is a real answer. Also used by the catalog rotation
/// (`catalog::CatalogHosts`) so the two policies cannot drift.
pub(crate) fn retryable(error: &EngineError) -> bool {
    match error {
        EngineError::TransientNetwork(_) => true,
        EngineError::UpstreamRejected { code } => (500..=599).contains(code),
        _ => false,
    }
}

/// `Content-Range: bytes <start>-<end>/<total>` must describe exactly what we
/// asked for, and the backup rendition must agree on the resource length
/// (`RemoteVideo.rangeSize`).
fn verify_content_range(
    headers: &HeaderMap,
    start: u64,
    end_inclusive: u64,
    total: u64,
) -> Result<(), EngineError> {
    let value = headers
        .get(header::CONTENT_RANGE)
        .and_then(|value| value.to_str().ok())
        .ok_or_else(|| EngineError::Http("upstream range response lacks Content-Range".into()))?;
    let spec = value
        .trim()
        .strip_prefix("bytes ")
        .ok_or_else(|| EngineError::Http("upstream Content-Range is malformed".into()))?;
    let (span, upstream_total) = spec
        .split_once('/')
        .ok_or_else(|| EngineError::Http("upstream Content-Range is malformed".into()))?;
    let (from, to) = span
        .split_once('-')
        .ok_or_else(|| EngineError::Http("upstream Content-Range is malformed".into()))?;
    let parsed_total = upstream_total
        .parse::<u64>()
        .map_err(|_| EngineError::Http("upstream Content-Range is malformed".into()))?;
    let last = end_inclusive.min(parsed_total.saturating_sub(1));
    if from.parse::<u64>().ok() != Some(start)
        || to.parse::<u64>().ok() != Some(last)
        || parsed_total != total
    {
        return Err(EngineError::Http(
            "upstream range does not match the requested byte window".into(),
        ));
    }
    Ok(())
}

// ------------------------------------------------------------------ registry

/// At most [`SLOT_LIMIT`] live slots, oldest first. A new slot evicts the oldest
/// one, and `stop` invalidates a token so it starts answering `404`.
#[derive(Clone, Default)]
pub struct StreamSlots {
    slots: Arc<Mutex<VecDeque<(String, StreamState)>>>,
}

impl StreamSlots {
    pub fn new() -> Self {
        Self::default()
    }

    /// Register a slot and return its opaque random token.
    pub fn insert(&self, state: StreamState) -> String {
        let token = random_token();
        if let Ok(mut slots) = self.slots.lock() {
            slots.push_back((token.clone(), state));
            while slots.len() > SLOT_LIMIT {
                slots.pop_front();
            }
        }
        token
    }

    /// Look up a live slot.
    pub fn get(&self, token: &str) -> Option<StreamState> {
        let slots = self.slots.lock().ok()?;
        slots
            .iter()
            .find(|(candidate, _)| candidate == token)
            .map(|(_, state)| state.clone())
    }

    /// Invalidate `token`; `true` when a slot was actually removed.
    pub fn stop(&self, token: &str) -> bool {
        let Ok(mut slots) = self.slots.lock() else {
            return false;
        };
        let before = slots.len();
        slots.retain(|(candidate, _)| candidate != token);
        slots.len() != before
    }

    /// Drop every slot.
    pub fn clear(&self) {
        if let Ok(mut slots) = self.slots.lock() {
            slots.clear();
        }
    }

    pub fn len(&self) -> usize {
        self.slots.lock().map(|slots| slots.len()).unwrap_or(0)
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

fn random_token() -> String {
    use rand::RngCore;
    let mut bytes = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut bytes);
    hex::encode(bytes)
}

// ------------------------------------------------------------------- routing

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct ByteRange {
    start: u64,
    /// Inclusive last byte, like the HTTP `Range` header.
    end: u64,
}

impl ByteRange {
    fn len(self) -> u64 {
        self.end - self.start + 1
    }
}

/// Parse a single-range `Range` header. `Err` means "not satisfiable".
fn parse_range(value: &str, total: u64) -> Result<Option<ByteRange>, ()> {
    if total == 0 {
        return Err(());
    }
    let spec = value
        .trim()
        .strip_prefix("bytes=")
        .ok_or(())?
        .split(',')
        .next()
        .unwrap_or("")
        .trim();
    let (from, to) = spec.split_once('-').ok_or(())?;
    let (from, to) = (from.trim(), to.trim());
    if from.is_empty() {
        let suffix = to.parse::<u64>().map_err(|_| ())?;
        if suffix == 0 {
            return Err(());
        }
        let len = suffix.min(total);
        return Ok(Some(ByteRange {
            start: total - len,
            end: total - 1,
        }));
    }
    let start = from.parse::<u64>().map_err(|_| ())?;
    let end = if to.is_empty() {
        total - 1
    } else {
        to.parse::<u64>().map_err(|_| ())?
    };
    if start >= total || end < start {
        return Err(());
    }
    Ok(Some(ByteRange {
        start,
        end: end.min(total - 1),
    }))
}

async fn serve_stream(
    State(slots): State<StreamSlots>,
    Path(token): Path<String>,
    method: Method,
    headers: HeaderMap,
) -> Response {
    let Some(state) = slots.get(&token) else {
        return (StatusCode::NOT_FOUND, "unknown stream").into_response();
    };
    let total = state.total();
    if total == 0 {
        return (StatusCode::NOT_FOUND, "unknown stream").into_response();
    }
    let requested = headers.get(header::RANGE).and_then(|v| v.to_str().ok());
    let range = match requested {
        None => ByteRange {
            start: 0,
            end: total - 1,
        },
        Some(value) => match parse_range(value, total) {
            Ok(Some(range)) => range,
            _ => {
                let mut response = Response::new(Body::from("range not satisfiable"));
                *response.status_mut() = StatusCode::RANGE_NOT_SATISFIABLE;
                let out = response.headers_mut();
                out.insert(
                    header::CONTENT_RANGE,
                    HeaderValue::from_str(&format!("bytes */{total}"))
                        .unwrap_or_else(|_| HeaderValue::from_static("bytes */0")),
                );
                out.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
                return response;
            }
        },
    };
    let partial = requested.is_some();
    let length = range.len();
    let mut response = if method == Method::HEAD {
        let mut response = Response::new(Body::empty());
        *response.status_mut() = if partial {
            StatusCode::PARTIAL_CONTENT
        } else {
            StatusCode::OK
        };
        response
    } else {
        let mut response = Response::new(streaming_body(state, range));
        *response.status_mut() = if partial {
            StatusCode::PARTIAL_CONTENT
        } else {
            StatusCode::OK
        };
        response
    };
    let out = response.headers_mut();
    out.insert(header::CONTENT_TYPE, HeaderValue::from_static("video/mp4"));
    out.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
    if let Ok(value) = HeaderValue::from_str(&length.to_string()) {
        out.insert(header::CONTENT_LENGTH, value);
    }
    if partial {
        if let Ok(value) =
            HeaderValue::from_str(&format!("bytes {}-{}/{}", range.start, range.end, total))
        {
            out.insert(header::CONTENT_RANGE, value);
        }
    }
    response
}

/// Stream `range` chunk by chunk so a full-file `GET` never materialises.
fn streaming_body(state: StreamState, range: ByteRange) -> Body {
    let stream = futures_util::stream::unfold(
        (state, range.start, range.end),
        |(state, position, last)| async move {
            if position > last {
                return None;
            }
            let want = ((last - position + 1) as usize).min(RANGE_CHUNK);
            match state.read_window(position, want).await {
                Ok(bytes) => {
                    let next = position + want as u64;
                    Some((Ok::<Bytes, std::io::Error>(bytes), (state, next, last)))
                }
                Err(error) => Some((
                    Err(std::io::Error::other(error.to_string())),
                    (state, last + 1, last),
                )),
            }
        },
    );
    Body::from_stream(stream)
}

/// Build the stream proxy router over a slot registry.
pub fn router(slots: StreamSlots) -> Router {
    Router::new()
        .route("/stream/{token}", get(serve_stream).head(serve_stream))
        .with_state(slots)
}

/// Decrypt a window of already-downloaded bytes (kept for offline tooling and
/// tests; the live proxy never downloads a whole rendition).
pub fn decrypt_window(
    source: &[u8],
    start: i64,
    end: i64,
    key: Option<&[u8; 16]>,
    prepared: &Prepared,
) -> Result<Vec<u8>, EngineError> {
    if start < 0 || end < start || end as usize > source.len() {
        return Err(EngineError::InvalidModel("bad range".into()));
    }
    decrypt(&source[start as usize..end as usize], start, key, prepared)
}
