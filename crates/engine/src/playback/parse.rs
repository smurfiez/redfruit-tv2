// SPDX-License-Identifier: GPL-3.0-only
// Playback model parsing (pure; no network/entitlement changes).
// Port of PlaybackModels.kt (hongguoTV commit 101dc55). GPL-3.0-only.

use crate::crypto::b64_decode;
use crate::error::EngineError;
use crate::identity::device::clean_url;
use crate::crypto::media_crypto::{decrypt_url, derive_key};
use serde_json::Value;

#[derive(Clone, Debug)]
pub struct Rendition {
    pub quality: i32,
    /// Whether the rendition is HEVC/H.265 encoded.
    pub is_hevc: bool,
    pub label: String,
    pub width: Option<i32>,
    pub height: Option<i32>,
    pub url: String,
    pub key: Option<[u8; 16]>,
    pub backup_url: Option<String>,
}

#[derive(Clone, Debug)]
pub struct StreamInfo {
    pub url: String,
    pub key: Option<[u8; 16]>,
    pub quality: String,
    pub backup_url: Option<String>,
}

pub fn s(v: &Value, k: &str) -> String {
    v.get(k).and_then(|x| x.as_str()).unwrap_or("").trim().to_string()
}

pub fn clean(s: &str) -> String {
    clean_url(s)
}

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

pub fn object_value(v: &Value) -> Option<Value> {
    match v {
        Value::Object(_) => Some(v.clone()),
        Value::String(st) => serde_json::from_str(st).ok(),
        _ => None,
    }
}

/// Never silently play a different episode from a batch response.
pub fn model(data: &Value, id: &str) -> Option<Value> {
    let entry = data.get(id).cloned().or_else(|| {
        if data.get("video_model").is_some() {
            Some(data.clone())
        } else {
            None
        }
    })?;
    let vm = entry.get("video_model")?;
    object_value(vm)
}

fn url(raw: &str) -> Option<String> {
    let cleaned = clean(raw);
    let t = cleaned.trim();
    let parsed = reqwest::Url::parse(t).ok()?;
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }
    Some(parsed.to_string())
}

pub fn fallback(model: &Value) -> Option<String> {
    let raw = model.get("fallback_api")?;
    let value = match raw {
        Value::Array(a) => a.first().and_then(|x| x.as_str()).unwrap_or("").to_string(),
        _ => object_value(raw)
            .and_then(|o| o.get("fallback_api").and_then(|x| x.as_str()).map(|s| s.to_string()))
            .or_else(|| raw.as_str().map(|s| s.to_string()))
            .unwrap_or_default(),
    };
    url(&value).filter(|u| u.starts_with("https://"))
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

fn is_bvc2(codec: &str) -> bool {
    codec.contains("bytevc2") || {
        // Regex (^|[^a-z0-9])bvc2([^a-z0-9]|$)
        let b = codec.as_bytes();
        let n = b.len();
        (0..n).any(|i| {
            b[i] == b'b' && i + 3 < n && &codec[i..i + 4] == "bvc2" && {
                let before_ok = i == 0 || !(b[i - 1].is_ascii_lowercase() || b[i - 1].is_ascii_digit());
                let after = i + 4;
                let after_ok = after >= n || !(b[after].is_ascii_lowercase() || b[after].is_ascii_digit());
                before_ok && after_ok
            }
        })
    }
}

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
    let seed = s(model, "key_seed");
    let seed = if seed.is_empty() { None } else { b64_decode(&seed).into() };
    let mut out = Vec::new();
    for (name, entry) in entries {
        let meta = entry.get("video_meta").cloned().unwrap_or(Value::Null);
        let codec = format!(
            "{} {} {}",
            s(&entry, "codec_type"),
            s(&entry, "gear_des_key"),
            s(&meta, "codec_type")
        )
        .to_lowercase();
        if is_bvc2(&codec) {
            continue;
        }
        let hevc = is_hevc_codec(&codec);
        let enc = entry.get("encrypt_info").cloned().unwrap_or(Value::Null);
        let spade = {
            let a = s(&enc, "spade_a");
            let a = if a.is_empty() { s(&entry, "spade_a") } else { a };
            if a.is_empty() { None } else { derive_key(&a).ok() }
        };
        if !enc.is_null() && spade.is_none() {
            let e = enc.get("encrypt").cloned().unwrap_or(Value::Bool(true));
            let skip = match &e {
                Value::Bool(false) => false,
                Value::Number(n) if n.as_i64() == Some(0) => false,
                Value::String(st) if st == "0" || st == "false" => false,
                _ => true,
            };
            if skip {
                continue;
            }
        }
        let decoded = |field: &str| -> Option<String> {
            let raw = clean(&s(&entry, field));
            if raw.is_empty() {
                return None;
            }
            if let Some(u) = url(&raw) {
                return Some(u);
            }
            // A URL-shaped value that failed validation (e.g. userinfo) must not be
            // fed to the base64 fallback (Kotlin catches the decode exception -> null).
            if raw.contains("://") {
                return None;
            }
            let dec = if let Some(sd) = &seed {
                decrypt_url(&raw, sd).ok()
            } else {
                String::from_utf8(b64_decode(&raw)).ok()
            };
            dec.and_then(|d| url(&d))
        };
        let backup = decoded("backup_url_1");
        let resolved = match decoded("main_url").or_else(|| decoded("play_url")).or(backup.clone()) {
            Some(r) => r,
            None => continue,
        };
        let backup = backup.filter(|b| *b != resolved);
        let width = s(&entry, "vwidth").parse::<i32>().ok().filter(|x| *x > 0).or_else(|| s(&meta, "vwidth").parse().ok().filter(|x| *x > 0));
        let height = s(&entry, "vheight").parse::<i32>().ok().filter(|x| *x > 0).or_else(|| s(&meta, "vheight").parse().ok().filter(|x| *x > 0));
        let dimensions = if width.unwrap_or(0) > 0 && height.unwrap_or(0) > 0 {
            width.unwrap().min(height.unwrap()).to_string()
        } else {
            String::new()
        };
        let qsrc = {
            let a = s(&entry, "quality_desc");
            if !a.is_empty() { a } else { s(&meta, "definition") }
        };
        let qsrc = if !qsrc.is_empty() {
            qsrc
        } else if !dimensions.is_empty() {
            dimensions
        } else {
            let mut c = s(&entry, "height");
            if c.is_empty() { c = s(&entry, "vheight"); }
            if c.is_empty() { c = s(&entry, "quality"); }
            if c.is_empty() { c = name.clone(); }
            c
        };
        let quality = quality_number(&qsrc);
        let label = {
            let a = s(&entry, "codec_type");
            if !a.is_empty() { a } else { s(&meta, "codec_type") }
        }
        .to_lowercase();
        out.push(Rendition {
            quality,
            label,
            width,
            height,
            url: resolved,
            key: spade,
            backup_url: backup,
            is_hevc: hevc,
        });
    }
    out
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
        .into_iter()
        .filter(|r| allow_hevc || !r.is_hevc)
        .map(|r| StreamInfo { url: r.url, key: r.key, quality: r.quality.to_string(), backup_url: r.backup_url })
        .collect()
}

/// True when a rendition's codec markers name HEVC/H.265.
fn is_hevc_codec(codec: &str) -> bool {
    codec.split(|c: char| !c.is_ascii_alphanumeric())
        .any(|token| matches!(token, "h265" | "hevc" | "265"))
}