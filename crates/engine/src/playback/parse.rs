// SPDX-License-Identifier: GPL-3.0-only
// Playback model parsing (pure; no network/entitlement changes).
// Port of PlaybackModels.kt, the `model`/`tabVideoModel` readers in
// ContentRepository.kt and the current-App branch of MobilePlayback.kt
// (hongguoTV commit 101dc55). GPL-3.0-only.

use crate::crypto::media_crypto::{decrypt_url, derive_key};
use crate::error::EngineError;
use crate::identity::device::clean_url;
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// One playable rendition row (`PlaybackModels.Rendition` + the extra metadata
/// the TV player needs to describe it).
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct Rendition {
    pub url: String,
    pub backup_url: Option<String>,
    /// Raw `spade_a` value; `None` for a clear rendition.
    pub key_b64: Option<String>,
    /// Height-shaped quality number (360/480/540/720/1080/2160), 0 when unknown.
    pub quality: i32,
    /// Normalised codec: `"h264"` or `"hevc"`.
    pub codec: String,
    pub width: u32,
    pub height: u32,
    pub bitrate: u64,
    /// Display label, e.g. `"1080P"` (`"自动"` when the quality is unknown).
    pub label: String,
}

impl Rendition {
    /// The decrypted-media key, derived from `spade_a` (`MediaCrypto.deriveKey`).
    pub fn key(&self) -> Option<[u8; 16]> {
        self.key_b64
            .as_deref()
            .filter(|raw| b64_try(raw).is_some())
            .and_then(|raw| derive_key(raw).ok())
    }
}

/// One episode's rendition set plus the route that produced it.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct StreamLadder {
    pub video_id: String,
    pub renditions: Vec<Rendition>,
    /// `"v5_single"` | `"v5_player"` | `"v5_preload"` | `"v5_video_tab"` |
    /// `"v5_alt_host"` | `"v5_alt_single"` | `"legacy_single"`.
    pub route_used: String,
}

/// Flat stream description kept for the CLI and the older single-source callers.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct StreamInfo {
    pub url: String,
    pub key: Option<[u8; 16]>,
    pub quality: String,
    pub backup_url: Option<String>,
}

impl From<&Rendition> for StreamInfo {
    fn from(rendition: &Rendition) -> Self {
        Self {
            url: rendition.url.clone(),
            key: rendition.key(),
            quality: rendition.quality.to_string(),
            backup_url: rendition.backup_url.clone(),
        }
    }
}

/// `entry.str(key)` in Kotlin: any scalar becomes its text form.
pub fn s(v: &Value, k: &str) -> String {
    match v.get(k) {
        Some(Value::String(text)) => text.trim().to_string(),
        Some(Value::Number(number)) => number.to_string(),
        Some(Value::Bool(flag)) => flag.to_string(),
        _ => String::new(),
    }
}

pub fn clean(s: &str) -> String {
    clean_url(s)
}

/// A non-zero business code is a permanent upstream rejection
/// (`PlaybackModels.checkStatus`).
pub fn check_status(data: &Value) -> Result<(), EngineError> {
    let code = data
        .get("Code")
        .and_then(|x| x.as_i64())
        .or_else(|| data.get("code").and_then(|x| x.as_i64()))
        .unwrap_or(0);
    if code != 0 {
        return Err(EngineError::UpstreamRejected { code: code as i32 });
    }
    Ok(())
}

/// `PlaybackModels.objectValue`: an object, or a JSON string carrying one.
pub fn object_value(v: &Value) -> Option<Value> {
    match v {
        Value::Object(_) => Some(v.clone()),
        Value::String(st) => serde_json::from_str(st).ok(),
        _ => None,
    }
}

/// Never silently play a different episode from a batch response.
///
/// Only the requested id is read — flat `data[id]` and the batch layout
/// `data["1004"][id]` (`MobilePlayback.ladder`).
pub fn model(data: &Value, id: &str) -> Option<Value> {
    let entry = data
        .get("1004")
        .and_then(|batch| batch.get(id))
        .or_else(|| data.get(id))?;
    object_value(entry.get("video_model")?)
}

/// `video_tab` layout: `data.video_model_data[id].video_model`, falling back to
/// a flat `data[id]` (`ContentRepository.tabVideoModel`).
pub fn tab_model(data: &Value, id: &str) -> Option<Value> {
    let rows = data.get("video_model_data").unwrap_or(data);
    let entry = rows.get(id)?;
    object_value(entry.get("video_model")?)
}

/// One safe absolute media URL: http(s) only, no embedded credentials
/// (`PlaybackModels.url`).
fn url(raw: &str) -> Option<String> {
    let cleaned = clean(raw);
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        return None;
    }
    let parsed = reqwest::Url::parse(trimmed).ok()?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return None;
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }
    Some(parsed.to_string())
}

/// Percent/base64 decode as the model key seed expects, without panicking on a
/// malformed value.
fn b64_try(raw: &str) -> Option<Vec<u8>> {
    use base64::Engine;
    let normalized: String = raw
        .chars()
        .map(|c| match c {
            '-' => '+',
            '_' => '/',
            other => other,
        })
        .collect();
    if normalized.len() % 4 == 1 {
        return None;
    }
    let mut padded = normalized;
    while !padded.len().is_multiple_of(4) {
        padded.push('=');
    }
    base64::engine::general_purpose::STANDARD
        .decode(padded.as_bytes())
        .ok()
}

/// Remove the audio-encrypt stream from a `fallback_api` URL: the TV player only
/// negotiates video renditions.
fn strip_audio_encrypt(url: &str) -> String {
    let Ok(mut parsed) = reqwest::Url::parse(url) else {
        return url.to_string();
    };
    let audio = parsed
        .query_pairs()
        .any(|(k, v)| k == "stream_type" && v == "audio_encrypt");
    if !audio {
        return url.to_string();
    }
    let kept: Vec<(String, String)> = parsed
        .query_pairs()
        .filter(|(k, v)| !(k == "stream_type" && v == "audio_encrypt"))
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    parsed.set_query(None);
    if !kept.is_empty() {
        parsed
            .query_pairs_mut()
            .extend_pairs(kept.iter().map(|(k, v)| (k.as_str(), v.as_str())));
    }
    parsed.to_string()
}

/// The `fallback_api` value: a bare URL, a JSON envelope around one, or a list
/// whose first entry is the negotiation endpoint.
fn fallback_value(raw: &Value) -> Option<String> {
    match raw {
        Value::Array(rows) => rows.iter().find_map(fallback_value),
        Value::String(text) => match serde_json::from_str::<Value>(text) {
            Ok(parsed) => fallback_value(&parsed),
            Err(_) => Some(text.clone()),
        },
        other => other.get("fallback_api").and_then(fallback_value),
    }
}

/// `PlaybackModels.fallback`: the VOD negotiation endpoint, https only, with the
/// audio-encrypt stream stripped.
pub fn fallback(model: &Value) -> Option<String> {
    let candidate = fallback_value(model.get("fallback_api")?)?;
    url(&candidate)
        .filter(|u| u.starts_with("https://"))
        .map(|u| strip_audio_encrypt(&u))
}

pub fn quality_number(value: &str) -> i32 {
    for q in ["2160", "1440", "1080", "720", "576", "540", "480", "360"] {
        if value.contains(q) {
            return q.parse().unwrap();
        }
    }
    match value {
        "1920" => 1080,
        "1280" => 720,
        "1024" => 576,
        "854" => 480,
        "640" => 360,
        _ => value.parse().unwrap_or(0),
    }
}

/// `bytevc2` / `bvc2` rows are dropped: they need the official app's decoder, not
/// the TV's platform decoders (`PlaybackModels.renditions`).
fn is_bvc2(codec: &str) -> bool {
    if codec.contains("bytevc2") {
        return true;
    }
    let b = codec.as_bytes();
    let n = b.len();
    (0..n).any(|i| {
        b[i] == b'b' && i + 4 <= n && &codec[i..i + 4] == "bvc2" && {
            let before_ok = i == 0 || !(b[i - 1].is_ascii_lowercase() || b[i - 1].is_ascii_digit());
            let after = i + 4;
            let after_ok =
                after >= n || !(b[after].is_ascii_lowercase() || b[after].is_ascii_digit());
            before_ok && after_ok
        }
    })
}

/// True when a rendition's codec markers name HEVC/H.265.
fn is_hevc_codec(codec: &str) -> bool {
    codec
        .split(|c: char| !c.is_ascii_alphanumeric())
        .any(|token| matches!(token, "h265" | "hevc" | "265"))
}

/// The `encrypt` flag says whether a row without a usable spade key still
/// carries clear bytes (`encryption.opt("encrypt") in [false, 0, "0", "false"]`).
fn is_clear(enc: &Value) -> bool {
    match enc.get("encrypt") {
        None => true,
        Some(Value::Bool(b)) => !*b,
        Some(Value::Number(n)) => n.as_i64() == Some(0),
        Some(Value::String(st)) => st == "0" || st == "false",
        Some(_) => false,
    }
}

fn int_field(v: &Value, key: &str) -> u64 {
    match v.get(key) {
        Some(Value::Number(n)) => n.as_u64().unwrap_or(0),
        Some(Value::String(st)) => st.trim().parse().unwrap_or(0),
        _ => 0,
    }
}

fn dimension(entry: &Value, meta: &Value, key: &str) -> u32 {
    let direct = int_field(entry, key);
    let nested = int_field(meta, key);
    let value = if direct > 0 { direct } else { nested };
    value.try_into().unwrap_or(u32::MAX)
}

/// `PlaybackModels.renditions`: every usable rendition, with a malformed row
/// isolated to itself.
pub fn renditions(model: &Value) -> Vec<Rendition> {
    let list = model.get("video_list");
    let entries: Vec<(String, Value)> = match list {
        Some(Value::Object(m)) => m
            .iter()
            .filter_map(|(k, v)| v.as_object().map(|_| (k.clone(), v.clone())))
            .collect(),
        Some(Value::Array(a)) => a
            .iter()
            .filter_map(|v| v.as_object().map(|_| (String::new(), v.clone())))
            .collect(),
        _ => Vec::new(),
    };
    let seed = {
        let raw = s(model, "key_seed");
        if raw.is_empty() { None } else { b64_try(&raw) }
    };
    entries
        .into_iter()
        .filter_map(|(name, entry)| rendition(&name, &entry, seed.as_deref()))
        .collect()
}

fn rendition(name: &str, entry: &Value, seed: Option<&[u8]>) -> Option<Rendition> {
    let meta = entry.get("video_meta").cloned().unwrap_or(Value::Null);
    let codec_raw = format!(
        "{} {} {}",
        s(entry, "codec_type"),
        s(entry, "gear_des_key"),
        s(&meta, "codec_type")
    )
    .to_lowercase();
    if is_bvc2(&codec_raw) {
        return None;
    }
    let enc = entry.get("encrypt_info").cloned().unwrap_or(Value::Null);
    let spade = {
        let nested = s(&enc, "spade_a");
        if nested.is_empty() { s(entry, "spade_a") } else { nested }
    };
    let key_b64 = Some(spade.clone()).filter(|raw| !raw.is_empty());
    match &key_b64 {
        // An unusable key drops the row instead of serving ciphertext as clear
        // media (the Kotlin `deriveKey` call throws inside `runCatching`).
        Some(raw) => {
            // The spade value has to be decodable before `deriveKey` sees it.
            b64_try(raw)?;
            derive_key(raw).ok()?;
        }
        None => {
            if enc.is_object() && !is_clear(&enc) {
                return None;
            }
        }
    }

    let decoded = |field: &str| -> Option<String> {
        let raw = clean(&s(entry, field));
        if raw.is_empty() {
            return None;
        }
        if let Some(u) = url(&raw) {
            return Some(u);
        }
        // A URL-shaped value that failed validation (userinfo, bad scheme) must
        // not be fed to the base64 fallback.
        if raw.contains("://") {
            return None;
        }
        let dec = match seed {
            Some(seed) => {
                // `decryptUrl` decodes the value itself; a malformed one is not
                // a URL and must not panic the parser.
                b64_try(&raw)?;
                decrypt_url(&raw, seed).ok()
            }
            None => b64_try(&raw).and_then(|bytes| String::from_utf8(bytes).ok()),
        };
        dec.and_then(|value| url(&value))
    };
    let backup = decoded("backup_url_1");
    let resolved = decoded("main_url")
        .or_else(|| decoded("play_url"))
        .or_else(|| backup.clone())?;
    let backup_url = backup.filter(|b| *b != resolved);

    let width = dimension(entry, &meta, "vwidth");
    let height = dimension(entry, &meta, "vheight");
    let dimensions = if width > 0 && height > 0 {
        width.min(height).to_string()
    } else {
        String::new()
    };
    let qsrc = {
        let described = {
            let a = s(entry, "quality_desc");
            if a.is_empty() { s(&meta, "definition") } else { a }
        };
        if !described.is_empty() {
            described
        } else if !dimensions.is_empty() {
            dimensions
        } else {
            let mut candidate = s(entry, "height");
            if candidate.is_empty() {
                candidate = s(entry, "vheight");
            }
            if candidate.is_empty() {
                candidate = s(entry, "quality");
            }
            if candidate.is_empty() {
                candidate = name.to_string();
            }
            candidate
        }
    };
    let quality = quality_number(&qsrc);
    let label = if quality > 0 {
        format!("{quality}P")
    } else {
        "自动".to_string()
    };
    let bitrate = int_field(entry, "bitrate")
        .max(int_field(&meta, "bitrate"))
        .max(int_field(&meta, "bit_rate"));
    Some(Rendition {
        url: resolved,
        backup_url,
        key_b64,
        quality,
        codec: if is_hevc_codec(&codec_raw) {
            "hevc".to_string()
        } else {
            "h264".to_string()
        },
        width,
        height,
        bitrate,
        label,
    })
}

pub fn candidates(model: &Value) -> Vec<StreamInfo> {
    candidates_for(model, true)
}

/// Resolve candidate streams, optionally excluding HEVC/H.265 renditions.
///
/// Players without an HEVC decoder pass `allow_hevc = false`: those rows are
/// dropped *before* selection so a compatible H.264 rendition wins instead of
/// an unplayable one.
pub fn candidates_for(model: &Value, allow_hevc: bool) -> Vec<StreamInfo> {
    renditions(model)
        .iter()
        .filter(|r| allow_hevc || r.codec != "hevc")
        .map(StreamInfo::from)
        .collect()
}
