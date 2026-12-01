// SPDX-License-Identifier: GPL-3.0-only
// Rendition selection: device codec profile + quality ceiling.
// Port of PlaybackModels.pick, the codec negotiation in MobilePlayback.kt and
// the URL safety rule in PlaybackModels.url (hongguoTV commit 101dc55).
// GPL-3.0-only.

use super::parse::{Rendition, StreamInfo};
use crate::error::EngineError;
use serde::{Deserialize, Serialize};

/// What the attached player can actually decode (`DeviceCodecProfile`).
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct DeviceCodecProfile {
    pub supports_hevc: bool,
    /// Panel height ceiling, e.g. 720 / 1080 / 2160.
    pub max_height: u32,
}

impl Default for DeviceCodecProfile {
    fn default() -> Self {
        Self {
            supports_hevc: true,
            max_height: 1080,
        }
    }
}

/// A rendition is playable only with an http(s) URL and no userinfo credentials.
pub fn is_playable(url: &str) -> bool {
    match reqwest::Url::parse(url) {
        Ok(u) => {
            matches!(u.scheme(), "http" | "https")
                && u.username().is_empty()
                && u.password().is_none()
        }
        Err(_) => false,
    }
}

/// The quality ceiling for one resolution: the smaller of the user's cap and the
/// panel height.
pub fn ceiling(profile: &DeviceCodecProfile, max_quality: i32) -> i32 {
    let user = if max_quality > 0 { max_quality } else { i32::MAX };
    user.min(profile.max_height as i32)
}

/// Pick the rendition to play.
///
/// A player without an HEVC decoder only ever gets H.264 rows unless the model
/// carries nothing else, in which case an HEVC row stays as a marked
/// compatibility fallback. Within the pool the highest quality at or below
/// [`ceiling`] wins; if every row exceeds it, the lowest available row is used
/// so playback still starts.
pub fn select<'a>(
    rows: &'a [Rendition],
    profile: &DeviceCodecProfile,
    max_quality: i32,
) -> Option<&'a Rendition> {
    if rows.is_empty() {
        return None;
    }
    let compatible: Vec<&Rendition> = rows
        .iter()
        .filter(|row| profile.supports_hevc || row.codec != "hevc")
        .collect();
    let pool = if compatible.is_empty() {
        rows.iter().collect()
    } else {
        compatible
    };
    let cap = ceiling(profile, max_quality);
    let known: Vec<&Rendition> = pool.iter().copied().filter(|row| row.quality > 0).collect();
    if let Some(hit) = known
        .iter()
        .copied()
        .filter(|row| row.quality <= cap)
        .max_by_key(|row| row.quality)
    {
        return Some(hit);
    }
    if let Some(lowest) = known.iter().copied().min_by_key(|row| row.quality) {
        return Some(lowest);
    }
    pool.first().copied()
}

/// The quality label the UI shows, with the compatibility marker
/// (`PlaybackModels.pick`) when the row needed a fallback.
pub fn marked_label(rendition: &Rendition, profile: &DeviceCodecProfile, max_quality: i32) -> String {
    let over_cap = rendition.quality > 0 && rendition.quality > ceiling(profile, max_quality);
    let over_codec = rendition.codec == "hevc" && !profile.supports_hevc;
    if over_cap || over_codec {
        format!("{}（兼容资源）", rendition.label)
    } else {
        rendition.label.clone()
    }
}

/// Port of `PlaybackModels.pick`: highest known quality <= maxQuality, else lowest known,
/// else first row; empty -> NoPlayableSource.
pub fn pick(rows: &[StreamInfo], max_quality: i32) -> Result<StreamInfo, EngineError> {
    let mut known: Vec<&StreamInfo> = rows.iter().filter(|r| r.quality.parse::<i32>().unwrap_or(0) > 0).collect();
    known.sort_by_key(|r| -r.quality.parse::<i32>().unwrap_or(0));
    let chosen = known
        .iter()
        .find(|r| r.quality.parse::<i32>().unwrap_or(0) <= max_quality)
        .copied()
        .or_else(|| known.last().copied())
        .or_else(|| rows.first());
    let chosen = chosen.ok_or(EngineError::NoPlayableSource)?;
    let q = chosen.quality.parse::<i32>().unwrap_or(0);
    let quality = if q > 0 {
        format!("{}P{}", q, if q > max_quality { "（兼容资源）" } else { "" })
    } else {
        "自动".to_string()
    };
    Ok(StreamInfo { quality, ..chosen.clone() })
}
