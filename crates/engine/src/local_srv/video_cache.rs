// SPDX-License-Identifier: GPL-3.0-only
// Disk-backed video cache: `<cache_dir>/video_cache/<sha256-key>.{mp4,meta}`,
// crash-safe `.part` → `.mp4` finalization and a 512 MiB LRU budget. Readers
// hold an open file descriptor so playback survives renames and unlinks.

use crate::error::EngineError;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::SystemTime;

/// Total disk budget for cached decrypted episodes under
/// `<cache_dir>/video_cache/`. Sized for batch-prewarm waves (3–4 episodes)
/// plus the active one; per-episode downloads stay capped at
/// [`MAX_CACHED_VIDEO_BYTES`].
pub const VIDEO_CACHE_LIMIT_BYTES: u64 = 512 * 1024 * 1024;
/// Per-episode cap so an unusually long video never dominates or exhausts storage.
pub const MAX_CACHED_VIDEO_BYTES: u64 = 64 * 1024 * 1024;

/// Sidecar metadata for a finalized cached episode.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CachedVideoMeta {
    pub video_id: String,
    pub total: u64,
    pub quality: String,
}

// ---------------------------------------------------------------- disk reader

/// Lock-free positioned reader over a cached (or still-downloading) file.
///
/// The handle stays valid across the `.part` → `.mp4` rename and even if the
/// file is unlinked while active playback is reading from it: POSIX keeps an
/// open descriptor usable in both cases.
#[derive(Clone)]
pub struct DiskBacking {
    file: Arc<std::fs::File>,
    ready_bytes: Arc<AtomicU64>,
}

impl DiskBacking {
    /// Bytes of the file that are known to be on disk and readable.
    pub fn ready_bytes(&self) -> u64 {
        self.ready_bytes.load(Ordering::Acquire)
    }

    /// Read exactly `len` bytes at absolute `offset`, off the tokio runtime's
    /// worker threads. Fails with [`EngineError::Http`] on I/O errors or a
    /// premature EOF (the file was truncated or deleted under us).
    pub async fn read_at(&self, offset: u64, len: usize) -> Result<Vec<u8>, EngineError> {
        let file = Arc::clone(&self.file);
        tokio::task::spawn_blocking(move || read_at_blocking(&file, offset, len))
            .await
            .map_err(|error| EngineError::Http(error.to_string()))?
    }
}

fn read_at_blocking(file: &std::fs::File, offset: u64, len: usize) -> Result<Vec<u8>, EngineError> {
    let mut buf = vec![0u8; len];
    let mut done = 0usize;
    #[cfg(unix)]
    {
        use std::os::unix::fs::FileExt;
        while done < len {
            let read = file
                .read_at(&mut buf[done..], offset + done as u64)
                .map_err(|error| EngineError::Http(error.to_string()))?;
            if read == 0 {
                return Err(EngineError::Http(format!(
                    "cached video ended early: offset {offset} (+{done}/{len})"
                )));
            }
            done += read;
        }
    }
    #[cfg(not(unix))]
    {
        // Portability fallback: positioned reads are unix-only, so serialize
        // seeks through a process-wide lock and read through a private clone.
        static SEEK_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
        let _guard = SEEK_LOCK.lock().ok();
        use std::io::{Read, Seek, SeekFrom};
        let mut file = file
            .try_clone()
            .map_err(|error| EngineError::Http(error.to_string()))?;
        while done < len {
            file.seek(SeekFrom::Start(offset + done as u64))
                .map_err(|error| EngineError::Http(error.to_string()))?;
            let read = file
                .read(&mut buf[done..])
                .map_err(|error| EngineError::Http(error.to_string()))?;
            if read == 0 {
                return Err(EngineError::Http(format!(
                    "cached video ended early: offset {offset} (+{done}/{len})"
                )));
            }
            done += read;
        }
    }
    Ok(buf)
}

// ---------------------------------------------------------------- disk writer

/// Sequential writer for an in-progress download into `<key>.part`.
///
/// `write_chunk` publishes every flushed byte through the shared
/// `ready_bytes` counter, so a reader cloned before the download started can
/// follow it. `finish` atomically finalizes the episode (metadata first, then
/// data, then the metadata rename) and trims the cache while keeping this key.
pub struct ProgressiveWriter {
    cache: VideoCache,
    key: String,
    part_path: PathBuf,
    file: std::io::BufWriter<std::fs::File>,
    ready_bytes: Arc<AtomicU64>,
    written: u64,
    finished: bool,
}

impl ProgressiveWriter {
    /// Bytes written (and published) so far.
    pub fn written(&self) -> u64 {
        self.written
    }

    /// Append, flush and publish a chunk of decrypted bytes.
    pub fn write_chunk(&mut self, bytes: &[u8]) -> std::io::Result<()> {
        self.file.write_all(bytes)?;
        self.file.flush()?;
        self.written += bytes.len() as u64;
        self.ready_bytes.store(self.written, Ordering::Release);
        Ok(())
    }

    /// Finalize the episode: flush, write the sidecar metadata, rename the
    /// `.part` file to `.mp4`, then rename `.meta.tmp` → `.meta` so a crash
    /// never leaves a `.mp4` without matching metadata. Trims the cache
    /// afterwards while keeping this episode.
    pub async fn finish(mut self, meta: &CachedVideoMeta) -> std::io::Result<()> {
        self.file.flush()?;
        let meta_tmp = self.cache.dir.join(format!("{}.meta.tmp", self.key));
        let meta_path = self.cache.dir.join(format!("{}.meta", self.key));
        let mp4_path = self.cache.dir.join(format!("{}.mp4", self.key));
        let bytes = serde_json::to_vec(meta)
            .map_err(|error| std::io::Error::new(std::io::ErrorKind::InvalidData, error))?;
        tokio::fs::write(&meta_tmp, bytes).await?;
        tokio::fs::rename(&self.part_path, &mp4_path).await?;
        tokio::fs::rename(&meta_tmp, &meta_path).await?;
        self.finished = true;
        self.cache.trim_preserving(Some(&self.key)).await;
        Ok(())
    }

    /// Abort an in-progress download: the `.part` file and any stale
    /// `.meta.tmp` are removed here, off the runtime's worker threads.
    /// `Drop` stays as a best-effort fallback for a writer that is simply
    /// dropped.
    pub async fn abort(mut self) {
        let meta_tmp = self.cache.dir.join(format!("{}.meta.tmp", self.key));
        let _ = tokio::fs::remove_file(&self.part_path).await;
        let _ = tokio::fs::remove_file(&meta_tmp).await;
        // Nothing left to clean up, so keep `Drop` from repeating the unlinks.
        self.finished = true;
    }
}

impl Drop for ProgressiveWriter {
    fn drop(&mut self) {
        if self.finished {
            return;
        }
        let meta_tmp = self.cache.dir.join(format!("{}.meta.tmp", self.key));
        let _ = std::fs::remove_file(&self.part_path);
        let _ = std::fs::remove_file(&meta_tmp);
    }
}

// ------------------------------------------------------------- cache manager

/// Bounded LRU cache of decrypted episodes under one directory.
///
/// Layout per episode key: `<key>.mp4` (data), `<key>.meta` (JSON sidecar).
/// In-progress downloads live in `<key>.part` / `<key>.meta.tmp` until
/// [`ProgressiveWriter::finish`] finalizes them.
#[derive(Clone)]
pub struct VideoCache {
    dir: PathBuf,
    capacity: u64,
}

impl VideoCache {
    pub fn new(dir: impl Into<PathBuf>) -> Self {
        Self::with_capacity(dir, VIDEO_CACHE_LIMIT_BYTES)
    }

    pub fn with_capacity(dir: impl Into<PathBuf>, capacity: u64) -> Self {
        Self {
            dir: dir.into(),
            capacity,
        }
    }

    /// Cache key = SHA-256 of the episode identity and the device's decoding
    /// capabilities, so a cached file is only ever reused by a player that can
    /// decode exactly those bytes.
    pub fn key(video_id: &str, max_quality: i32, supports_hevc: bool, max_height: u32) -> String {
        hex::encode(Sha256::digest(format!(
            "{video_id}|{max_quality}|{supports_hevc}|{max_height}"
        )))
    }

    /// Open a fully downloaded, intact episode and mark it recently used.
    ///
    /// Any mismatch (missing or corrupt metadata, `total == 0`, truncated
    /// data) deletes the broken pair and returns `None` so the caller can
    /// re-download from scratch.
    pub async fn open_complete(&self, key: &str) -> Option<(DiskBacking, CachedVideoMeta)> {
        let meta_path = self.dir.join(format!("{key}.meta"));
        let mp4_path = self.dir.join(format!("{key}.mp4"));
        let Ok(text) = tokio::fs::read_to_string(&meta_path).await else {
            return None;
        };
        let Ok(meta) = serde_json::from_str::<CachedVideoMeta>(&text) else {
            self.delete_pair(key).await;
            return None;
        };
        if meta.total == 0 {
            self.delete_pair(key).await;
            return None;
        }
        // One blocking round-trip off the runtime: open, size check and both
        // LRU `touch`es, which are what `trim_preserving` reads as recency.
        let total = meta.total;
        let opened = tokio::task::spawn_blocking(move || {
            let file = std::fs::File::open(&mp4_path).ok()?;
            if file.metadata().map(|m| m.len()).unwrap_or(0) != total {
                return None;
            }
            touch(&mp4_path);
            touch(&meta_path);
            Some(file)
        })
        .await
        .ok()?;
        let Some(file) = opened else {
            self.delete_pair(key).await;
            return None;
        };
        Some((
            DiskBacking {
                file: Arc::new(file),
                ready_bytes: Arc::new(AtomicU64::new(meta.total)),
            },
            meta,
        ))
    }

    /// Start an in-progress download. The returned [`ProgressiveWriter`] owns
    /// the `.part` write handle; the [`DiskBacking`] shares its progress
    /// counter so playback can start before the download finishes.
    pub async fn begin_write(
        &self,
        key: &str,
    ) -> std::io::Result<(ProgressiveWriter, DiskBacking)> {
        let part_path = self.dir.join(format!("{key}.part"));
        let dir = self.dir.clone();
        let part = part_path.clone();
        // `create_dir_all` plus both `open(2)` calls go through the blocking
        // pool: on slow eMMC they can stall a runtime worker.
        let (file, read_file) = tokio::task::spawn_blocking(move || -> std::io::Result<_> {
            std::fs::create_dir_all(&dir)?;
            let file = std::fs::OpenOptions::new()
                .create(true)
                .write(true)
                .truncate(true)
                .open(&part)?;
            let read_file = std::fs::File::open(&part)?;
            Ok((file, read_file))
        })
        .await??;
        let ready_bytes = Arc::new(AtomicU64::new(0));
        let writer = ProgressiveWriter {
            cache: self.clone(),
            key: key.to_string(),
            part_path,
            file: std::io::BufWriter::new(file),
            ready_bytes: Arc::clone(&ready_bytes),
            written: 0,
            finished: false,
        };
        let backing = DiskBacking {
            file: Arc::new(read_file),
            ready_bytes,
        };
        Ok((writer, backing))
    }

    /// Remove stale `<key>.part` / `<key>.tmp` artifacts from interrupted
    /// runs; finalized `.mp4` / `.meta` pairs are left untouched.
    pub async fn cleanup_orphaned_parts(&self) {
        let Ok(mut entries) = tokio::fs::read_dir(&self.dir).await else {
            return;
        };
        while let Ok(Some(entry)) = entries.next_entry().await {
            let path = entry.path();
            let partial = path
                .extension()
                .is_some_and(|ext| ext == "part" || ext == "tmp");
            if partial {
                let _ = tokio::fs::remove_file(&path).await;
            }
        }
    }

    /// Total bytes held by episode data (`.mp4` finalized or `.part` pending).
    pub async fn total_bytes(&self) -> u64 {
        let mut total = 0;
        let Ok(mut entries) = tokio::fs::read_dir(&self.dir).await else {
            return 0;
        };
        while let Ok(Some(entry)) = entries.next_entry().await {
            if let Ok(meta) = entry.metadata().await {
                let video_file = entry
                    .path()
                    .extension()
                    .is_some_and(|ext| ext == "mp4" || ext == "part");
                if meta.is_file() && video_file {
                    total += meta.len();
                }
            }
        }
        total
    }

    /// Drop every cached file; returns the bytes freed.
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

    /// Evict the least recently used episodes until the total is back under
    /// the budget. `keep_key` (an in-progress or about-to-be-played episode)
    /// is never evicted.
    pub async fn trim_preserving(&self, keep_key: Option<&str>) {
        let mut files: Vec<(String, PathBuf, u64, SystemTime)> = Vec::new();
        let mut total = 0u64;
        let Ok(mut entries) = tokio::fs::read_dir(&self.dir).await else {
            return;
        };
        while let Ok(Some(entry)) = entries.next_entry().await {
            let path = entry.path();
            if !path.extension().is_some_and(|ext| ext == "mp4") {
                continue;
            }
            let Ok(meta) = entry.metadata().await else {
                continue;
            };
            let Some(key) = path.file_stem().and_then(|stem| stem.to_str()) else {
                continue;
            };
            total += meta.len();
            let modified = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
            files.push((key.to_string(), path, meta.len(), modified));
        }
        if total <= self.capacity {
            return;
        }
        files.sort_by_key(|(_, _, _, modified)| *modified);
        for (key, path, len, _) in files {
            if total <= self.capacity {
                break;
            }
            if keep_key == Some(key.as_str()) {
                continue;
            }
            let _ = tokio::fs::remove_file(&path).await;
            let _ = tokio::fs::remove_file(self.dir.join(format!("{key}.meta"))).await;
            total = total.saturating_sub(len);
        }
    }

    /// Delete a corrupt `<key>.mp4` + `<key>.meta` pair.
    async fn delete_pair(&self, key: &str) {
        let _ = tokio::fs::remove_file(self.dir.join(format!("{key}.mp4"))).await;
        let _ = tokio::fs::remove_file(self.dir.join(format!("{key}.meta"))).await;
    }
}

/// Mark a cached file as most recently used without extra dependencies.
fn touch(path: &Path) {
    if let Ok(file) = std::fs::OpenOptions::new().write(true).open(path) {
        let _ = file.set_modified(SystemTime::now());
    }
}
