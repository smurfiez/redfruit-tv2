// SPDX-License-Identifier: GPL-3.0-only
//! Series detail with the full episode directory and producer info.
//!
//! Ported from hongguoTV commit 101dc55 (`EpisodeDirectory.kt:12-40`,
//! `ContentRepository.kt:828-864` detail merge, `ContentRepository.kt:412-430`
//! card metadata and `Producers.kt:13-28`). GPL-3.0-only.
//!
//! Since 2026-11-27 the website detail only exposes a few preview episode ids,
//! so the App directory (`data.item_data_list[].item_id`) is authoritative when
//! it is complete: numeric, distinct, and at least as long as the declared
//! `episode_cnt` (or `series_episode_info.episode_cnt`). Preview ids that fail
//! that check are replaced by the ordered directory instead of being shown.

use crate::catalog::home::card_from;
use crate::error::EngineError;
use serde_json::Value;
use std::sync::LazyLock;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize, PartialEq)]
pub struct EpisodeRef {
    pub id: String,
    pub number: u32,
    pub title: String,
    pub duration_ms: Option<u64>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize, PartialEq)]
pub struct ProducerInfo {
    pub id: String,
    pub name: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct SeriesDetail {
    pub id: String,
    pub title: String,
    pub cover_url: String,
    pub description: String,
    pub tags: Vec<String>,
    pub status_label: String,
    pub total_episodes: u32,
    pub producer: Option<ProducerInfo>,
    pub upcoming: bool,
    pub episodes: Vec<EpisodeRef>,
}

/// `EpisodeDirectory.numericId` — episode ids are decimal digits only.
static NUMERIC_ID: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^[0-9]{1,30}$").unwrap());

/// A `media_id` is a positive 64-bit decimal quantity (`Producers.parse`).
static POSITIVE_ID: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^[1-9][0-9]{0,29}$").unwrap());

/// Parse a detail JSON body into a `SeriesDetail`. Pure function — no network.
pub fn detail_merge(body: &str) -> Result<SeriesDetail, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let j: Value = serde_json::from_str(body.trim_start_matches('\u{feff}')).map_err(|_| {
        EngineError::InvalidModel("detail response is not recognisable JSON".into())
    })?;
    let code = int_of(&j, &["code", "Code"]).unwrap_or(0);
    if code != 0 {
        return Err(EngineError::UpstreamRejected {
            code: code as i32,
        });
    }

    let card = card_from(&j);
    let id = if card.id.is_empty() {
        text_of(&j, &["id", "series_id"]).unwrap_or_default()
    } else {
        card.id
    };
    let expected = expected_count(&j).max(card.episode_count);
    let mut episodes = parse_episodes(&j);
    let total_episodes = expected.max(episodes.len() as u32);
    // The App directory replaces preview ids; a directory that fails the
    // "numeric, distinct, size >= expected" check is ignored, never trimmed.
    if let Some(directory) = directory_ids(&j, total_episodes) {
        episodes = episodes_from_ids(&directory, &episodes);
    }
    let total_episodes = total_episodes.max(episodes.len() as u32);

    Ok(SeriesDetail {
        producer: producer_from(&j, &id),
        id,
        title: card.title,
        cover_url: card.cover_url,
        description: card.synopsis.unwrap_or_default(),
        tags: card.tags,
        status_label: text_of(&j, &["status", "status_label"]).unwrap_or_else(|| "连载中".into()),
        total_episodes,
        upcoming: card.upcoming,
        episodes,
    })
}

/// `EpisodeDirectory.expectedCount`: the largest declared episode count.
fn expected_count(root: &Value) -> u32 {
    let direct = int_of(root, &["episode_cnt", "total_episodes"]).unwrap_or(0);
    let series = field(root, "series_episode_info")
        .and_then(|info| int_of(info, &["episode_cnt"]))
        .unwrap_or(0);
    direct.max(series).max(0) as u32
}

/// Ordered directory ids, preferring the website list (`fromWeb`) over the App
/// directory, exactly as `fetchDetail` does.
fn directory_ids(root: &Value, expected: u32) -> Option<Vec<String>> {
    let web: Option<Vec<String>> = field(root, "vid_list")
        .and_then(Value::as_array)
        .map(|rows| {
            rows.iter()
                .filter_map(Value::as_str)
                .map(|id| id.trim().to_string())
                .collect()
        });
    if let Some(ids) = web.filter(|ids| valid_directory(ids, expected)) {
        return Some(ids);
    }
    let items = field(root, "item_data_list").and_then(Value::as_array)?;
    let ids: Vec<String> = items
        .iter()
        .map(|row| text_of(row, &["item_id", "item_id_str", "vid"]).unwrap_or_default())
        .collect();
    valid_directory(&ids, expected).then_some(ids)
}

/// `EpisodeDirectory.valid`: non-empty, long enough, numeric, distinct.
fn valid_directory(ids: &[String], expected: u32) -> bool {
    !ids.is_empty()
        && ids.len() as u32 >= expected
        && ids.iter().all(|id| NUMERIC_ID.is_match(id))
        && ids.iter().collect::<std::collections::HashSet<_>>().len() == ids.len()
}

/// Build the ordered episode list, keeping known titles and durations.
fn episodes_from_ids(ids: &[String], existing: &[EpisodeRef]) -> Vec<EpisodeRef> {
    ids.iter()
        .enumerate()
        .map(|(index, id)| {
            let number = index as u32 + 1;
            let known = existing.iter().find(|episode| &episode.id == id);
            EpisodeRef {
                id: id.clone(),
                number,
                title: known
                    .map(|episode| episode.title.clone())
                    .filter(|title| !title.is_empty())
                    .unwrap_or_else(|| format!("第 {number} 集")),
                duration_ms: known.and_then(|episode| episode.duration_ms),
            }
        })
        .collect()
}

/// Already-normalised episode rows (`episodes[]`).
fn parse_episodes(root: &Value) -> Vec<EpisodeRef> {
    let Some(rows) = field(root, "episodes").and_then(Value::as_array) else {
        return Vec::new();
    };
    rows.iter()
        .enumerate()
        .filter_map(|(index, row)| {
            let id = text_of(row, &["id", "item_id", "vid"])?;
            let number = int_of(row, &["number", "index"])
                .filter(|number| *number > 0)
                .map(|number| number as u32)
                .unwrap_or(index as u32 + 1);
            Some(EpisodeRef {
                id,
                number,
                title: text_of(row, &["title", "name"]).unwrap_or_default(),
                duration_ms: int_of(row, &["duration_ms"])
                    .and_then(|duration| u64::try_from(duration).ok()),
            })
        })
        .collect()
}

/// Producer for `series_id`.
///
/// A `producer` object is used directly; otherwise the multi-detail rows the
/// producer rail is built from (`Producers.parse`: `book_id` → `media_id` +
/// `author`) are matched on `book_id`.
fn producer_from(root: &Value, series_id: &str) -> Option<ProducerInfo> {
    if let Some(object) = field(root, "producer").filter(|producer| producer.is_object()) {
        let id = text_of(object, &["id", "media_id"]).unwrap_or_default();
        let name = text_of(object, &["name", "author"]).unwrap_or_default();
        if !id.is_empty() || !name.is_empty() {
            return Some(ProducerInfo { id, name });
        }
    }
    let rows = field(root, "data").and_then(Value::as_array)?;
    let row = rows.iter().find(|row| match text_of(row, &["book_id"]) {
        Some(book_id) => book_id == series_id,
        // A single-row payload already identifies the series it describes.
        None => rows.len() == 1,
    })?;
    let name = text_of(row, &["author"])?;
    let media = text_of(row, &["media_id"]).unwrap_or_default();
    Some(ProducerInfo {
        id: if POSITIVE_ID.is_match(&media) {
            media
        } else {
            String::new()
        },
        name,
    })
}

/// First present field on the body or inside its `data` object.
fn field<'a>(root: &'a Value, key: &str) -> Option<&'a Value> {
    root.get(key).or_else(|| {
        root.get("data")
            .and_then(|data| data.as_object())
            .and_then(|data| data.get(key))
    })
}

fn int_of(value: &Value, keys: &[&str]) -> Option<i64> {
    for key in keys {
        match value.get(*key) {
            Some(Value::Number(number)) => {
                if let Some(parsed) = number.as_i64() {
                    return Some(parsed);
                }
                if let Some(parsed) = number.as_f64() {
                    return Some(parsed as i64);
                }
            }
            Some(Value::String(raw)) => {
                if let Ok(parsed) = raw.trim().parse::<i64>() {
                    return Some(parsed);
                }
            }
            _ => {}
        }
    }
    None
}

fn text_of(value: &Value, keys: &[&str]) -> Option<String> {
    for key in keys {
        if let Some(Value::String(raw)) = value.get(*key) {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                return Some(trimmed.to_string());
            }
        }
    }
    None
}
