// SPDX-License-Identifier: GPL-3.0-only
//! Related works — franchise/season rows for the Detail screen.
//! Ported from hongguoTV commit 101dc55 (`RelatedWorks.kt:25-80`). GPL-3.0-only.

use crate::catalog::clean_url;
use crate::catalog::home::SeriesCard;
use crate::catalog::search::is_series_id;
use crate::error::EngineError;
use serde_json::Value;
use std::sync::LazyLock;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct RelatedWork {
    pub series: SeriesCard,
    pub season_number: Option<u32>,
    pub upcoming: bool,
}

/// `…第X季` at the very end of a title.
static SEASON_SUFFIX: LazyLock<regex::Regex> = LazyLock::new(|| {
    regex::Regex::new(r"^(.*?)第?([0-9零〇一二两三四五六七八九十百]+)季$").unwrap()
});

/// A final season may end in 「完结篇」: 「…第三季完结篇」 is season 3 of 「…」.
/// Only that edition — 「第X季」 elsewhere in a title can be part of the name itself.
static SEASON_WITH_EDITION: LazyLock<regex::Regex> = LazyLock::new(|| {
    regex::Regex::new(r"^(.*?)第([0-9零〇一二两三四五六七八九十百]+)季\s*(?:完结篇|完結篇)$")
        .unwrap()
});

/// Parse a related-works body, dropping `current_id` itself.
///
/// Kotlin `RelatedWorks.parse(raw, currentId)`: only short-drama rows
/// (`content_type` 1004 playable / 1007 upcoming) are actionable; novels and
/// audio are intentionally excluded.
pub fn parse_related(body: &str, current_id: &str) -> Result<Vec<RelatedWork>, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let root: Value = serde_json::from_str(body).map_err(|_| {
        EngineError::InvalidModel("related works response is not recognisable JSON".into())
    })?;
    let code = int_of(&root, &["code", "Code"]).unwrap_or(-1);
    if code != 0 {
        return Err(EngineError::UpstreamRejected { code: code as i32 });
    }
    let cells = root
        .get("data")
        .and_then(Value::as_array)
        .ok_or_else(|| EngineError::InvalidModel("related works data format changed".into()))?;

    let mut works: Vec<RelatedWork> = Vec::new();
    for cell in cells {
        // The legacy `/related/v1` envelope tags the rail `show_type 547` /
        // `相关作品`; the signed plan feed (`from=select_panel_recommend`) ships
        // the same rail as `show_type 401` / `更多好剧`. Accept both; any other
        // cell (e.g. `show_type 3` 编辑推荐) is not the related rail.
        let is_related = matches!(int_of(cell, &["show_type"]), Some(547) | Some(401))
            || matches!(
                text_of(cell, "cell_name").as_deref(),
                Some("相关作品") | Some("更多好剧")
            );
        if !is_related {
            continue;
        }
        let Some(rows) = cell.get("video_data").and_then(Value::as_array) else {
            continue;
        };
        for row in rows {
            let id = text_of(row, "series_id").unwrap_or_default();
            let title = text_of(row, "title").unwrap_or_default();
            let content_type = int_of(row, &["content_type"]).unwrap_or(0);
            // The plan feed tags playable dramas `content_type 1` (the same
            // value the home feed uses); the legacy envelope uses `1004`
            // (playable) and `1007` (upcoming). Novels/audio (`1001`, …) are
            // intentionally excluded.
            if id == current_id
                || !is_series_id(&id)
                || title.is_empty()
                || !matches!(content_type, 1 | 1004 | 1007)
            {
                continue;
            }
            let upcoming = content_type == 1007;
            let episode_count = int_of(row, &["episode_cnt"]).unwrap_or(0).max(0);
            let disable_play = row
                .get("disable_play")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            if !upcoming && (disable_play || episode_count <= 0) {
                continue;
            }
            let season_index = int_of(row, &["season_index"]).unwrap_or(0).max(0) as u32;
            let season_number = Some(season_index)
                .filter(|index| *index > 0)
                .or_else(|| season_marker(&title).and_then(|(_, number)| number));
            let cover = text_of(row, "cover").unwrap_or_default();
            let description = text_of(row, "video_desc").unwrap_or_default();
            works.push(RelatedWork {
                series: SeriesCard {
                    id,
                    title,
                    cover_url: clean_url(&cover),
                    badge: if upcoming {
                        "待上线".to_string()
                    } else {
                        format!("全 {episode_count} 集")
                    },
                    tags: Vec::new(),
                    episode_count: episode_count as u32,
                    score: String::new(),
                    first_episode_id: String::new(),
                    synopsis: Some(description).filter(|text| !text.is_empty()),
                    upcoming,
                },
                season_number,
                upcoming,
            });
        }
    }

    let mut seen = std::collections::HashSet::new();
    works.retain(|work| seen.insert(work.series.id.clone()));
    // Unknown season indexes sort last so a labelled row always comes first.
    works.sort_by_key(|work| work.season_number.unwrap_or(u32::MAX));
    Ok(works)
}

/// Parse a related-works body without excluding any series.
pub fn related_works(body: &str) -> Result<Vec<RelatedWork>, EngineError> {
    parse_related(body, "")
}

/// Order related works chronologically (season, then title stem).
pub fn order_by_season(works: Vec<RelatedWork>) -> Vec<RelatedWork> {
    let mut sorted = works;
    sorted.sort_by_key(|work| {
        (
            work.season_number.unwrap_or(u32::MAX),
            title_stem(&work.series.title),
        )
    });
    sorted
}

/// `RelatedWorks.ordered`: the current series' own seasons first, then the rest by
/// title stem and season index.
pub fn ordered(current: &SeriesCard, rows: Vec<RelatedWork>) -> Vec<RelatedWork> {
    let current_stem = title_stem(&current.title);
    let mut sorted = rows;
    sorted.sort_by_key(|work| {
        let stem = title_stem(&work.series.title);
        let same_franchise = if stem == current_stem { 0 } else { 1 };
        let season = work
            .season_number
            .filter(|index| *index > 0)
            .or_else(|| season_marker(&work.series.title).and_then(|(_, n)| n))
            .unwrap_or(1);
        (same_franchise, stem, season)
    });
    sorted
}

/// `RelatedWorks.nextSeason` — the next season of `current_series` for auto-play.
///
/// Conservative: identical title stem, exactly `season + 1`, playable and unique.
/// A series without a readable season marker is season 1; an unreadable marker
/// (unknown Chinese numeral) never advances.
pub fn next_season(current_series: &SeriesCard, rows: &[RelatedWork]) -> Option<RelatedWork> {
    let title = current_series.title.trim();
    let number = match season_marker(title) {
        None => 1,
        Some((_, None)) => return None,
        Some((_, Some(number))) => number,
    };
    let current_stem = title_stem(title);
    if current_stem.is_empty() {
        return None;
    }
    let candidates: Vec<&RelatedWork> = rows
        .iter()
        .filter(|row| {
            let candidate = row.series.title.trim();
            let from_title = season_marker(candidate).and_then(|(_, number)| number);
            let index = row.season_number.filter(|index| *index > 0).or(from_title);
            !row.upcoming
                && row.series.id != current_series.id
                && index == Some(number + 1)
                && (from_title.is_none() || from_title == index)
                && title_stem(candidate) == current_stem
        })
        .collect();
    if candidates.len() == 1 {
        Some(candidates[0].clone())
    } else {
        None
    }
}

/// The season marker in `title`: the title before it and its number (`None` when
/// the Chinese numeral is not readable).
pub fn season_marker(title: &str) -> Option<(String, Option<u32>)> {
    let trimmed = title.trim();
    let found = SEASON_SUFFIX
        .captures(trimmed)
        .or_else(|| SEASON_WITH_EDITION.captures(trimmed))?;
    let prefix = found
        .get(1)
        .map(|captured| captured.as_str().to_string())
        .unwrap_or_default();
    let number = found
        .get(2)
        .and_then(|captured| season_number(captured.as_str()));
    Some((prefix, number))
}

/// The season number in a title, if the marker is present and readable.
pub fn title_season_number(title: &str) -> Option<u32> {
    season_marker(title).and_then(|(_, number)| number)
}

/// `RelatedWorks.stem` — the title without its season marker, punctuation, spaces.
pub fn title_stem(title: &str) -> String {
    let base = season_marker(title)
        .map(|(prefix, _)| prefix)
        .unwrap_or_else(|| title.trim().to_string());
    base.chars().filter(|c| c.is_alphanumeric()).collect()
}

/// `RelatedWorks.seasonNumber`: Arabic digits or a Chinese numeral (十/百/两/〇).
fn season_number(value: &str) -> Option<u32> {
    if let Ok(number) = value.parse::<i64>() {
        return if number > 0 {
            Some(number as u32)
        } else {
            None
        };
    }
    let digits = "零一二三四五六七八九";
    let mut total = 0i64;
    let mut digit = 0i64;
    for ch in value.chars() {
        match ch {
            '十' | '百' => {
                total += digit.max(1) * if ch == '十' { 10 } else { 100 };
                digit = 0;
            }
            '两' => digit = 2,
            '〇' => digit = 0,
            _ => {
                let index = digits.chars().position(|digit_char| digit_char == ch)?;
                digit = index as i64;
            }
        }
    }
    let number = total + digit;
    if number > 0 {
        Some(number as u32)
    } else {
        None
    }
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

fn text_of(value: &Value, key: &str) -> Option<String> {
    match value.get(key) {
        Some(Value::String(raw)) => {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chinese_and_arabic_season_markers_are_read() {
        assert_eq!(title_season_number("重返1993 第二季"), Some(2));
        assert_eq!(title_season_number("重返1993 第2季"), Some(2));
        // 「第X季」 inside a title is part of its name, not a season marker.
        assert_eq!(title_season_number("爱在第三季的我们"), None);
        assert_eq!(title_season_number("大结局 第三季完结篇"), Some(3));
        assert_eq!(title_season_number("十季"), Some(10));
        assert_eq!(title_season_number("十二季"), Some(12));
        // A bare trailing number is not a marker (it would corrupt 「重返1993」).
        assert_eq!(title_season_number("重返1993 2"), None);
    }

    #[test]
    fn stems_drop_the_marker_and_punctuation() {
        assert_eq!(title_stem("重返1993·第二季"), "重返1993");
        assert_eq!(title_stem("重返 1993"), "重返1993");
    }

    /// Live plan feed shape (`from=select_panel_recommend`): the rail is a
    /// `show_type 401` / `更多好剧` cell whose playable rows carry
    /// `content_type 1` or `1004`, while `show_type 3` cells and novels stay out.
    const PLAN_RELATED_BODY: &str = r#"{
      "code": 0,
      "data": [
        {
          "show_type": 401,
          "cell_name": "更多好剧",
          "video_data": [
            {"series_id": "211", "title": "推荐剧一", "content_type": 1, "episode_cnt": 80, "cover": "https://cdn.test/211.jpg", "video_desc": "简介一"},
            {"series_id": "212", "title": "推荐剧二", "content_type": 1004, "episode_cnt": 60},
            {"series_id": "213", "title": "同名小说", "content_type": 1001, "episode_cnt": 10},
            {"series_id": "214", "title": "已下架", "content_type": 1, "episode_cnt": 0, "disable_play": true}
          ]
        },
        {
          "show_type": 3,
          "cell_name": "编辑推荐",
          "video_data": [
            {"series_id": "215", "title": "无关推荐", "content_type": 1, "episode_cnt": 10}
          ]
        }
      ]
    }"#;

    #[test]
    fn parse_related_accepts_the_live_plan_feed_cell() {
        let ids = |body: &str, current: &str| {
            parse_related(body, current)
                .unwrap()
                .into_iter()
                .map(|w| w.series.id)
                .collect::<Vec<_>>()
        };
        // Only the 401 更多好剧 cell contributes; novels and disable_play rows drop.
        assert_eq!(
            ids(PLAN_RELATED_BODY, ""),
            vec!["211".to_string(), "212".to_string()]
        );
        // The current series is excluded from its own related rail.
        assert_eq!(ids(PLAN_RELATED_BODY, "211"), vec!["212".to_string()]);
        let first = parse_related(PLAN_RELATED_BODY, "").unwrap().remove(0);
        assert_eq!(first.series.title, "推荐剧一");
        assert_eq!(first.series.synopsis.as_deref(), Some("简介一"));
        assert_eq!(first.series.episode_count, 80);
    }
}
