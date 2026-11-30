// SPDX-License-Identifier: GPL-3.0-only
// Rendition selection (pick/isPlayable).
// Port of PlaybackModels.pick + URL safety (hongguoTV commit 101dc55). GPL-3.0-only.

use super::parse::StreamInfo;
use crate::error::EngineError;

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