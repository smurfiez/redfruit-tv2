// SPDX-License-Identifier: GPL-3.0-only
// Localhost rustls image proxy: allowlisted https hosts, a bounded 64 MiB disk
// LRU cache keyed by the SHA-256 of the URL, 10 s timeout and a 4 MiB body cap.
// Port of RemoteVideo.kt image proxy (hongguoTV commit 101dc55). GPL-3.0-only.

use crate::error::EngineError;
use futures_util::StreamExt;
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

/// Largest image body the proxy will buffer.
pub const MAX_IMAGE_BYTES: usize = 4 * 1024 * 1024;
/// Upstream image timeout.
pub const IMAGE_TIMEOUT_SECS: u64 = 10;
/// Disk budget of the LRU cache under `<cache_dir>/img_cache/`.
pub const CACHE_LIMIT_BYTES: u64 = 64 * 1024 * 1024;
/// Image CDN suffixes the proxy is allowed to reach (SSRF guard).
///
/// `fqnovelpic.com` is where catalog covers actually live
/// (`p3-reading-sign.fqnovelpic.com/novel-pic/...`); without it every poster is
/// rejected and the UI shows its fallback tile.
pub const ALLOWED_HOST_SUFFIXES: [&str; 5] = [
    ".byteimg.com",
    ".snssdk.com",
    ".fqnovel.com",
    ".fqnovelpic.com",
    ".toutiaoimg.com",
];
/// Content types the proxy will hand back to the player.
pub const ALLOWED_CONTENT_TYPES: [&str; 9] = [
    "image/jpeg",
    "image/png",
    "image/webp",
    "image/gif",
    "image/bmp",
    "image/x-icon",
    "image/avif",
    "image/heic",
    "image/heif",
];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Image {
    pub bytes: Vec<u8>,
    pub content_type: String,
}

/// Build the rustls client used for image fetches.
pub fn build_image_client() -> Result<reqwest::Client, EngineError> {
    reqwest::Client::builder()
        .timeout(Duration::from_secs(IMAGE_TIMEOUT_SECS))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map_err(|error| EngineError::BuildClient(error.to_string()))
}

/// Validate an image URL against the CDN allowlist.
///
/// Rejects everything that could turn the proxy into an SSRF gadget: non-https
/// schemes, literal IP hosts, `localhost`, embedded userinfo and any host that
/// is not under the allowlisted CDN suffixes.
pub fn validate_image_url(raw: &str) -> Result<reqwest::Url, EngineError> {
    let url = reqwest::Url::parse(raw.trim())
        .map_err(|_| EngineError::InvalidModel("malformed image url".into()))?;
    if url.scheme() != "https" {
        return Err(EngineError::InvalidModel("unsupported image scheme".into()));
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(EngineError::InvalidModel("image url carries userinfo".into()));
    }
    let host = url
        .host_str()
        .ok_or_else(|| EngineError::InvalidModel("image url has no host".into()))?;
    if host.parse::<std::net::IpAddr>().is_ok() {
        return Err(EngineError::InvalidModel("image host must not be an IP".into()));
    }
    if host.eq_ignore_ascii_case("localhost") || host.to_ascii_lowercase().ends_with(".localhost") {
        return Err(EngineError::InvalidModel("image host must not be local".into()));
    }
    let allowed = ALLOWED_HOST_SUFFIXES
        .iter()
        .any(|suffix| host.len() > suffix.len() && host.to_ascii_lowercase().ends_with(suffix));
    if !allowed {
        return Err(EngineError::InvalidModel("image host is not allowlisted".into()));
    }
    Ok(url)
}

/// Fetch an allowlisted image. See [`fetch_image_raw`] for the transport rules.
pub async fn fetch_image(
    client: &reqwest::Client,
    raw_url: &str,
    referer: &str,
) -> Result<Image, EngineError> {
    let url = validate_image_url(raw_url)?;
    fetch_image_raw(client, &url, referer).await
}

/// Fetch an already-parsed URL, enforcing the content-type allowlist, the 10 s
/// timeout and the [`MAX_IMAGE_BYTES`] body cap. Host policy lives in
/// [`validate_image_url`] (`fetch_image`) so this stays usable against a local
/// fixture server in tests.
pub async fn fetch_image_raw(
    client: &reqwest::Client,
    url: &reqwest::Url,
    referer: &str,
) -> Result<Image, EngineError> {
    let mut request = client
        .get(url.clone())
        .timeout(Duration::from_secs(IMAGE_TIMEOUT_SECS));
    if !referer.is_empty() {
        request = request.header(reqwest::header::REFERER, referer);
    }
    let response = request
        .send()
        .await
        .map_err(|error| EngineError::Http(error.to_string()))?;
    if !response.status().is_success() {
        return Err(EngineError::UpstreamRejected {
            code: response.status().as_u16() as i32,
        });
    }
    let content_type = response
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .unwrap_or("")
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    if !ALLOWED_CONTENT_TYPES.contains(&content_type.as_str()) {
        return Err(EngineError::InvalidModel(
            "disallowed image content-type".into(),
        ));
    }
    if let Some(length) = response.content_length() {
        if length > MAX_IMAGE_BYTES as u64 {
            return Err(EngineError::InvalidModel("image exceeds the 4 MiB cap".into()));
        }
    }
    let mut bytes: Vec<u8> = Vec::new();
    let mut stream = response.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk.map_err(|error| EngineError::Http(error.to_string()))?;
        if bytes.len() + chunk.len() > MAX_IMAGE_BYTES {
            return Err(EngineError::InvalidModel("image exceeds the 4 MiB cap".into()));
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(Image {
        bytes,
        content_type,
    })
}

// ---------------------------------------------------------------- disk cache

/// Bounded disk cache: `<dir>/<sha256(url)>.bin` plus a `.type` sidecar, evicting
/// the least recently used entry once the budget is exceeded.
pub struct ImageCache {
    dir: PathBuf,
    capacity: u64,
}

impl ImageCache {
    pub fn new(dir: impl Into<PathBuf>) -> Self {
        Self::with_capacity(dir, CACHE_LIMIT_BYTES)
    }

    pub fn with_capacity(dir: impl Into<PathBuf>, capacity: u64) -> Self {
        Self {
            dir: dir.into(),
            capacity,
        }
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    pub fn capacity(&self) -> u64 {
        self.capacity
    }

    /// Cache key = SHA-256 of the absolute URL.
    ///
    /// Signed CDN URLs are normalized first: the ephemeral ByteDance/fqnovelpic
    /// signing params (`x-expires`, `x-signature`, `x-orig-authkey`, `lk3s`,
    /// `from`) rotate on every upstream response, so hashing the raw URL would
    /// re-download the same cover on each new signature. URLs without those
    /// params hash their raw bytes unchanged.
    pub fn key(url: &str) -> String {
        let normalized = Self::normalize_url(url);
        let mut hasher = Sha256::new();
        hasher.update(normalized.as_bytes());
        hex::encode(hasher.finalize())
    }

    /// Strip the rotating signature params from a URL, keeping scheme, host,
    /// path and every remaining query param in their original (deterministic)
    /// order. Returns the input untouched when it does not parse or carries no
    /// ephemeral param.
    fn normalize_url(url: &str) -> String {
        const EPHEMERAL: [&str; 5] = ["x-expires", "x-signature", "x-orig-authkey", "lk3s", "from"];
        let Ok(parsed) = reqwest::Url::parse(url) else {
            return url.to_string();
        };
        let query = parsed.query().unwrap_or_default();
        let signed = query
            .split('&')
            .filter_map(|pair| pair.split('=').next())
            .any(|key| EPHEMERAL.contains(&key.to_ascii_lowercase().as_str()));
        if !signed {
            return url.to_string();
        }
        let mut out = format!(
            "{}://{}{}",
            parsed.scheme(),
            parsed.host_str().unwrap_or_default(),
            parsed.path()
        );
        if let Some(port) = parsed.port() {
            // `host_str()` excludes the port; keep it when explicit.
            let host_with_port = format!("{}:{}", parsed.host_str().unwrap_or_default(), port);
            out = format!("{}://{}{}", parsed.scheme(), host_with_port, parsed.path());
        }
        let kept: Vec<String> = query
            .split('&')
            .filter(|pair| {
                let key = pair.split('=').next().unwrap_or_default();
                !EPHEMERAL.contains(&key.to_ascii_lowercase().as_str())
            })
            .map(|pair| pair.to_string())
            .collect();
        if !kept.is_empty() {
            out.push('?');
            out.push_str(&kept.join("&"));
        }
        out
    }

    fn paths(&self, url: &str) -> (PathBuf, PathBuf) {
        let key = Self::key(url);
        (
            self.dir.join(format!("{key}.bin")),
            self.dir.join(format!("{key}.type")),
        )
    }

    /// Read a cached image and mark it as recently used.
    pub async fn get(&self, url: &str) -> Option<Image> {
        let (bytes_path, type_path) = self.paths(url);
        let bytes = tokio::fs::read(&bytes_path).await.ok()?;
        let content_type = tokio::fs::read_to_string(&type_path).await.ok()?;
        touch(&bytes_path);
        touch(&type_path);
        Some(Image {
            bytes,
            content_type: content_type.trim().to_string(),
        })
    }

    /// Store an image and trim the directory back under the budget.
    pub async fn put(&self, url: &str, image: &Image) -> std::io::Result<()> {
        tokio::fs::create_dir_all(&self.dir).await?;
        let (bytes_path, type_path) = self.paths(url);
        tokio::fs::write(&bytes_path, &image.bytes).await?;
        tokio::fs::write(&type_path, &image.content_type).await?;
        self.trim().await;
        Ok(())
    }

    /// Cache-through load: allowlist check, cache hit, otherwise fetch and store.
    pub async fn load(
        &self,
        client: &reqwest::Client,
        raw_url: &str,
        referer: &str,
    ) -> Result<Image, EngineError> {
        let url = validate_image_url(raw_url)?;
        if let Some(hit) = self.get(raw_url).await {
            return Ok(hit);
        }
        let image = fetch_image_raw(client, &url, referer).await?;
        // Caching is an optimisation: a disk failure must not break the UI,
        // but it must also not stay silent (a misconfigured cache dir would
        // otherwise never be noticed — 0 bytes cached forever).
        if let Err(err) = self.put(raw_url, &image).await {
            eprintln!(
                "redfruit: image cache write failed ({}): {err}",
                self.dir.display()
            );
        }
        Ok(image)
    }

    /// Total bytes held by cached images.
    pub async fn total_bytes(&self) -> u64 {
        let mut total = 0;
        let Ok(mut entries) = tokio::fs::read_dir(&self.dir).await else {
            return 0;
        };
        while let Ok(Some(entry)) = entries.next_entry().await {
            if let Ok(meta) = entry.metadata().await {
                if meta.is_file() && entry.path().extension().is_some_and(|ext| ext == "bin") {
                    total += meta.len();
                }
            }
        }
        total
    }

    /// Drop every cached image; returns the bytes freed.
    pub async fn clear(&self) -> u64 {
        let freed = self.total_bytes().await;
        let Ok(mut entries) = tokio::fs::read_dir(&self.dir).await else {
            return 0;
        };
        while let Ok(Some(entry)) = entries.next_entry().await {
            if entry.path().is_file() {
                let _ = tokio::fs::remove_file(entry.path()).await;
            }
        }
        freed
    }

    async fn trim(&self) {
        let mut files: Vec<(PathBuf, u64, SystemTime)> = Vec::new();
        let mut total = 0u64;
        let Ok(mut entries) = tokio::fs::read_dir(&self.dir).await else {
            return;
        };
        while let Ok(Some(entry)) = entries.next_entry().await {
            let path = entry.path();
            if !path.extension().is_some_and(|ext| ext == "bin") {
                continue;
            }
            let Ok(meta) = entry.metadata().await else {
                continue;
            };
            total += meta.len();
            let modified = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
            files.push((path, meta.len(), modified));
        }
        if total <= self.capacity {
            return;
        }
        files.sort_by_key(|(_, _, modified)| *modified);
        for (path, len, _) in files {
            if total <= self.capacity {
                break;
            }
            let sidecar = path.with_extension("type");
            let _ = tokio::fs::remove_file(&path).await;
            let _ = tokio::fs::remove_file(&sidecar).await;
            total = total.saturating_sub(len);
        }
    }
}

/// Mark a cached file as most recently used without extra dependencies.
fn touch(path: &Path) {
    if let Ok(file) = std::fs::OpenOptions::new().write(true).open(path) {
        let _ = file.set_modified(SystemTime::now());
    }
}
