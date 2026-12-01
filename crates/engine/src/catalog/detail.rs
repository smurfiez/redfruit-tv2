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

/// Flatten the App `multi-detail` envelope into the shape the rest of this
/// module parses.
///
/// The signed endpoint answers `{"code":0,"data":[{...}]}` where the book uses
/// App field names (`book_name`, `abstract`, `thumb_url`, `chapter_number`) —
/// not the web `series_*` names the shared card parser expects. Aliasing here
/// keeps one parser for both shapes.
fn normalize_envelope(j: Value) -> Value {
    let Some(data) = j.get("data") else {
        return j;
    };
    let Some(book) = data.as_array().and_then(|rows| rows.first()).or_else(|| {
        data.is_object().then_some(data)
    }) else {
        return j;
    };
    // Only the App shape is rewritten; a canonical body must pass through
    // untouched, otherwise `episodes` / producer rows at the root are lost.
    let looks_like_app_book = book.as_object().is_some_and(|book| {
        book.contains_key("book_name") || book.contains_key("original_book_name")
    });
    if !looks_like_app_book {
        return j;
    }
    let Some(book) = book.as_object() else {
        return j;
    };

    let mut out = book.clone();
    let alias = |out: &mut serde_json::Map<String, Value>, to: &str, from: &[&str]| {
        if out.contains_key(to) {
            return;
        }
        if let Some(value) = from.iter().find_map(|key| out.get(*key).cloned()) {
            out.insert(to.to_string(), value);
        }
    };
    alias(&mut out, "series_id", &["book_id", "id"]);
    alias(&mut out, "series_name", &["book_name", "original_book_name"]);
    alias(&mut out, "series_cover", &["thumb_url", "bookshelf_thumb_url"]);
    // `card_from` reads the synopsis from `series_intro`, so the App `abstract`
    // has to land there — aliasing a `synopsis` key would be dead.
    alias(
        &mut out,
        "series_intro",
        &["abstract", "book_abstract_v2", "description", "book_abstract"],
    );
    alias(&mut out, "episode_cnt", &["chapter_number", "serial_count", "video_cnt"]);
    // `tags` arrives as a comma-joined string; the card parser wants a list.
    if !out.contains_key("category_list") {
        if let Some(Value::String(tags)) = out.get("tags").cloned() {
            let rows: Vec<Value> = tags
                .split(',')
                .map(str::trim)
                .filter(|tag| !tag.is_empty())
                .map(|tag| Value::String(tag.to_string()))
                .collect();
            out.insert("category_list".to_string(), Value::Array(rows));
        }
    }

    // Parse from the root: `card_from` and the count helpers read top-level keys,
    // so the book is inlined rather than left under `data`.
    out.insert(
        "code".to_string(),
        j.get("code").cloned().unwrap_or(Value::from(0)),
    );
    // The same `data` rows are the credit source (`Producers.parse`): the row
    // whose `book_id` matches the series carries `media_id` (studio) and `author`
    // (name). Keep the array alongside the inlined book; `field` reads the root
    // first, so nothing else changes.
    if data.is_array() {
        out.insert("data".to_string(), data.clone());
    }
    Value::Object(out)
}

/// Parse a detail JSON body into a `SeriesDetail`. Pure function — no network.
pub fn detail_merge(body: &str) -> Result<SeriesDetail, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let j: Value = serde_json::from_str(body.trim_start_matches('\u{feff}')).map_err(|_| {
        EngineError::InvalidModel("detail response is not recognisable JSON".into())
    })?;
    let j = normalize_envelope(j);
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
        status_label: status_label(&j),
        total_episodes,
        upcoming: card.upcoming,
        episodes,
    })
}

/// Parse the player's `video_detail` body into the ordered episode directory.
///
/// This is the missing half of the detail screen: `multi-detail` carries the
/// metadata and only first/last chapter ids, while the player read carries the
/// full `video_list` (`vid` / `vid_index` / `title` / `duration`).
pub fn episodes_from_series(body: &str) -> Result<Vec<EpisodeRef>, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let j: Value = serde_json::from_str(body.trim_start_matches('\u{feff}')).map_err(|_| {
        EngineError::InvalidModel("series response is not recognisable JSON".into())
    })?;
    let code = int_of(&j, &["code", "Code"]).unwrap_or(0);
    if code != 0 {
        return Err(EngineError::UpstreamRejected {
            code: code as i32,
        });
    }
    let data = field(&j, "data").unwrap_or(&j);
    let video = field(data, "video_data").unwrap_or(data);
    let Some(rows) = field(video, "video_list").and_then(Value::as_array) else {
        return Ok(Vec::new());
    };
    let mut episodes: Vec<EpisodeRef> = Vec::with_capacity(rows.len());
    for row in rows {
        let id = text_of(row, &["vid", "id"]).unwrap_or_default();
        if id.is_empty() {
            continue;
        }
        if row.get("disable_play").and_then(Value::as_bool) == Some(true) {
            continue;
        }
        let number = int_of(row, &["vid_index", "number"]).unwrap_or(0) as u32;
        episodes.push(EpisodeRef {
            id,
            number,
            // The vendor repeats the series synopsis in every episode `title`,
            // which is useless on a TV grid; fall back to a short label.
            title: text_of(row, &["title"])
                .filter(|title| !title.is_empty() && title.chars().count() <= 24)
                .unwrap_or_else(|| format!("第{number}集")),
            duration_ms: int_of(row, &["duration"]).map(|d| d as u64 * 1000),
        });
    }
    episodes.sort_by_key(|episode| episode.number);
    Ok(episodes)
}

/// Human status label.
///
/// The App envelope reports status as a small integer (`2` = serialising,
/// `0` = finished); the web envelope already carries a word. Printing the raw
/// number is meaningless on a TV, so integers are mapped and anything else is
/// passed through.
fn status_label(root: &Value) -> String {
    match text_of(root, &["status", "status_label"]) {
        Some(text) if text == "0" => "已完结".to_string(),
        Some(text) if text == "2" => "连载中".to_string(),
        Some(text) if !text.is_empty() && text.parse::<u32>().is_err() => text,
        _ => "连载中".to_string(),
    }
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
    // The App envelope carries both `book_id` (the row the caller asked for) and
    // a distinct `series_id`; either can identify the credit row.
    let row = rows
        .iter()
        .find(|row| {
            ["book_id", "series_id"]
                .iter()
                .any(|key| text_of(row, &[*key]).is_some_and(|id| id == series_id))
        })
        // A single-row payload already identifies the series it describes.
        .or_else(|| if rows.len() == 1 { rows.first() } else { None })?;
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
