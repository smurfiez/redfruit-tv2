// SPDX-License-Identifier: GPL-3.0-only
//! Search and autocomplete suggestions.
//! Ported from hongguoTV commit 101dc55 (`SearchPayload.kt`, `ContentType.kt`,
//! `ContentRepository.kt:546-615`). GPL-3.0-only.

use crate::catalog::home::{CatalogPage, SeriesCard};
use crate::catalog::clean_url;
use crate::error::EngineError;
use serde_json::Value;
use std::sync::LazyLock;

/// The upstream splits results into per-content-type tabs (`ContentType.kt`).
/// Never mix them: a comic tab carries a different id space from short dramas.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SearchKind {
    Comic,
    Short,
}

impl SearchKind {
    /// `ContentType.searchTab` — 19 for 漫剧, 11 for 短剧.
    pub fn tab_type(self) -> i64 {
        match self {
            SearchKind::Comic => 19,
            SearchKind::Short => 11,
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            SearchKind::Comic => "漫剧",
            SearchKind::Short => "短剧",
        }
    }
}

/// One parsed search tab (`SearchPayload.Page`).
#[derive(Clone, Debug, Default)]
pub struct SearchPage {
    pub items: Vec<SeriesCard>,
    pub has_more: bool,
    pub search_id: String,
    pub passback: String,
    pub next_offset: Option<i64>,
}

impl SearchPage {
    /// Normalise into the shared catalog page. `next_cursor` prefers the numeric
    /// `next_offset` the tab returns and falls back to the opaque `passback` token.
    pub fn into_catalog_page(self, page: i32) -> CatalogPage {
        let next_cursor = self
            .next_offset
            .map(|offset| offset.to_string())
            .or_else(|| Some(self.passback.clone()).filter(|passback| !passback.is_empty()));
        CatalogPage {
            items: self.items,
            page,
            next_cursor,
            has_more: self.has_more,
        }
    }
}

/// Parse a search body with the default tab (短剧), no keyword re-ranking, page 1.
pub fn search_feed(body: &str) -> Result<CatalogPage, EngineError> {
    search_feed_for(body, SearchKind::Short, "", 1)
}

/// Parse a search body for `kind`, re-rank the tab by `keyword`, tag `page`.
pub fn search_feed_for(
    body: &str,
    kind: SearchKind,
    keyword: &str,
    page: i32,
) -> Result<CatalogPage, EngineError> {
    let mut found = search_page(body, kind)?.into_catalog_page(page);
    found.items = prioritize(found.items, keyword);
    Ok(found)
}

/// `SearchPayload.parse`: read the tab whose `tab_type` matches `kind`.
pub fn search_page(body: &str, kind: SearchKind) -> Result<SearchPage, EngineError> {
    // A 200 with a blank body is an upstream failure, never "no results".
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let root: Value = serde_json::from_str(body.trim_start_matches('\u{feff}')).map_err(|_| {
        EngineError::InvalidModel("search response is not recognisable JSON".into())
    })?;
    let code = int_of(&root, &["code", "Code"]).unwrap_or(-1);
    if code != 0 {
        return Err(EngineError::UpstreamRejected {
            code: code as i32,
        });
    }

    let tabs = root
        .get("search_tabs")
        .or_else(|| root.get("data").and_then(|d| d.get("search_tabs")))
        .and_then(Value::as_array)
        .ok_or_else(|| {
            EngineError::InvalidModel("search payload has no search_tabs".into())
        })?;
    let tab = tabs
        .iter()
        .find(|tab| int_of(tab, &["tab_type"]).unwrap_or(-1) == kind.tab_type())
        .ok_or_else(|| {
            EngineError::InvalidModel(format!("{} search tab is unavailable", kind.label()))
        })?;
    let rows = tab.get("data").and_then(Value::as_array).ok_or_else(|| {
        EngineError::InvalidModel("search tab has no data rows".into())
    })?;

    let mut items: Vec<SeriesCard> = Vec::new();
    for cell in rows {
        // `lynx_data` carries the rendered cell either as an object or as a JSON string.
        let embedded: Option<Value> = match cell.get("lynx_data") {
            Some(Value::Object(object)) => Some(Value::Object(object.clone())),
            Some(Value::String(raw)) => serde_json::from_str::<Value>(raw).ok(),
            _ => None,
        };
        let mut cells: Vec<&Value> = vec![cell];
        if let Some(Value::Object(embedded)) = &embedded {
            if let Some(inner) = embedded.get("cell_data").and_then(Value::as_array) {
                cells.extend(inner.iter());
            }
        }
        for row in cells {
            let videos: Vec<&Value> = match row.get("video_data") {
                Some(Value::Array(list)) => list.iter().collect(),
                Some(single @ Value::Object(_)) => vec![single],
                _ => Vec::new(),
            };
            for video in videos {
                // A multi-season cell has one row heading but several distinct videos.
                let id = first_text(video, &["series_id"])
                    .or_else(|| first_text(row, &["book_id"]))
                    .or_else(|| first_text(row, &["search_result_id"]))
                    .unwrap_or_default();
                let title = clean_title(
                    &first_text(video, &["series_name", "series_title", "title"])
                        .or_else(|| {
                            row.get("search_high_light")
                                .and_then(|h| h.get("title"))
                                .and_then(|t| first_text(t, &["text"]))
                        })
                        .or_else(|| first_text(row, &["cell_name"]))
                        .unwrap_or_default(),
                );
                if !is_series_id(&id) || title.is_empty() {
                    continue;
                }
                let count = int_of(video, &["episode_cnt"]).unwrap_or(0).max(0);
                let cover = first_text(video, &["cover", "cover_url", "series_cover"])
                    .unwrap_or_default();
                let description = first_text(video, &["video_desc", "series_intro"])
                    .unwrap_or_default();
                let subtitle = first_text(video, &["sub_title"]).unwrap_or_default();
                items.push(SeriesCard {
                    id,
                    title,
                    cover_url: clean_url(&cover),
                    badge: if count > 0 {
                        format!("全 {count} 集")
                    } else {
                        first_text(video, &["rec_text"]).unwrap_or_default()
                    },
                    tags: subtitle
                        .split('·')
                        .map(str::trim)
                        .filter(|tag| !tag.is_empty())
                        .map(String::from)
                        .collect(),
                    episode_count: count as u32,
                    score: String::new(),
                    first_episode_id: String::new(),
                    synopsis: Some(description).filter(|text| !text.is_empty()),
                    upcoming: false,
                });
            }
        }
    }

    Ok(SearchPage {
        items,
        // Bug 6: `has_more` may live on the tab, under `data` or at the root;
        // when no explicit flag exists, a non-empty `passback` or a positive
        // `next_offset` still means more pages follow.
        has_more: {
            let explicit = tab
                .get("has_more")
                .or_else(|| tab.get("tab_has_more"))
                .or_else(|| tab.get("is_more"))
                .or_else(|| root.get("data").and_then(|d| d.get("has_more")))
                .or_else(|| root.get("has_more"));
            let next_offset = int_of(tab, &["next_offset"])
                .or_else(|| root.get("data").and_then(|d| int_of(d, &["next_offset"])))
                .filter(|offset| *offset >= 0);
            let passback = first_text(tab, &["passback"])
                .or_else(|| {
                    root.get("data")
                        .and_then(|d| first_text(d, &["passback"]))
                })
                .unwrap_or_default();
            match explicit {
                Some(value) => flag_of(Some(value)),
                None => !passback.is_empty() || next_offset.is_some_and(|offset| offset > 0),
            }
        },
        search_id: first_text(tab, &["search_id"])
            .or_else(|| root.get("data").and_then(|d| first_text(d, &["search_id"])))
            .unwrap_or_default(),
        passback: first_text(tab, &["passback"])
            .or_else(|| root.get("data").and_then(|d| first_text(d, &["passback"])))
            .unwrap_or_default(),
        next_offset: int_of(tab, &["next_offset"])
            .or_else(|| root.get("data").and_then(|d| int_of(d, &["next_offset"])))
            .filter(|offset| *offset >= 0),
    })
}

/// `SearchPayload.prioritize`: keep every server hit, but rank title matches to
/// the front (exact → prefix → contains → season-suffix match), leaving the
/// remaining server-returned hits in their relevance order at the back.
///
/// Bug 6: dropping non-title server hits broke genre / actor / trope searches
/// (e.g. `"霸总"`), where the server deliberately returns dramas the keyword
/// does not literally contain. `sort_by_key` is a stable sort, so Tier 4 rows
/// preserve the upstream order.
pub fn prioritize(items: Vec<SeriesCard>, keyword: &str) -> Vec<SeriesCard> {
    let mut unique: Vec<SeriesCard> = Vec::new();
    for item in items {
        if !unique.iter().any(|seen| seen.id == item.id) {
            unique.push(item);
        }
    }

    let query = normalized(keyword);
    if query.is_empty() {
        return unique;
    }
    // The server resolves pinyin/initials; a Chinese title can never contain the
    // Latin query, so re-ranking here would scramble a perfectly ordered feed.
    if query.chars().any(|c| c.is_ascii_lowercase())
        && query.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
    {
        return unique;
    }
    let series_query = SEASON_MARKER.replace_all(&query, "").to_string();
    let series_usable = series_query.chars().count() >= 2;
    let mut ranked: Vec<(u8, SeriesCard)> = unique
        .into_iter()
        .map(|item| {
            let title = normalized(&item.title);
            let tier = if title == query {
                0
            } else if title.starts_with(&query) {
                1
            } else if title.contains(&query) {
                2
            } else if series_usable && title.contains(&series_query) {
                3
            } else {
                4
            };
            (tier, item)
        })
        .collect();
    ranked.sort_by_key(|(tier, _)| *tier);
    ranked.into_iter().map(|(_, item)| item).collect()
}

/// `第X季` / `第X部` / `第X集` suffix inside a search keyword.
static SEASON_MARKER: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"第[零〇一二三四五六七八九十百千万两0-9]+[季部集]").unwrap());

/// Integer read from the first present key (org.json `optInt` semantics).
fn int_of(value: &Value, keys: &[&str]) -> Option<i64> {
    for key in keys {
        match value.get(*key) {
            Some(Value::Number(n)) => {
                if let Some(i) = n.as_i64() {
                    return Some(i);
                }
                if let Some(f) = n.as_f64() {
                    return Some(f as i64);
                }
            }
            Some(Value::String(s)) => {
                if let Ok(parsed) = s.trim().parse::<i64>() {
                    return Some(parsed);
                }
            }
            _ => {}
        }
    }
    None
}

/// First non-blank trimmed string among `keys` (org.json `str` + `ifEmpty` chains).
fn first_text(value: &Value, keys: &[&str]) -> Option<String> {
    for key in keys {
        if let Some(Value::String(s)) = value.get(*key) {
            let trimmed = s.trim();
            if !trimmed.is_empty() {
                return Some(trimmed.to_string());
            }
        }
    }
    None
}

/// `has_more` accepts boolean, number and `"1"/"true"` spellings.
fn flag_of(value: Option<&Value>) -> bool {
    match value {
        Some(Value::Bool(flag)) => *flag,
        Some(Value::Number(n)) => n.as_i64().unwrap_or(0) != 0,
        Some(Value::String(s)) => s == "1" || s.eq_ignore_ascii_case("true"),
        _ => false,
    }
}

/// Upstream series ids are decimal digits only (max 30).
pub(crate) fn is_series_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 30 && id.chars().all(|c| c.is_ascii_digit())
}

/// `Jsoup.parse(value).text()` — titles arrive with `<em>` highlight markup.
fn clean_title(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    let mut in_tag = false;
    for ch in value.chars() {
        match ch {
            '<' => in_tag = true,
            '>' if in_tag => in_tag = false,
            _ if in_tag => {}
            _ => out.push(ch),
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// `SearchPayload.normalized`: NFKC + lowercase, letters/digits only.
///
/// The NFKC half needs a unicode table the engine does not carry, so full-width
/// forms are left as-is; case folding and punctuation stripping are preserved.
pub(crate) fn normalized(value: &str) -> String {
    value
        .to_lowercase()
        .chars()
        .filter(|c| c.is_alphanumeric())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn card(id: &str, title: &str) -> SeriesCard {
        SeriesCard {
            id: id.into(),
            title: title.into(),
            cover_url: String::new(),
            badge: String::new(),
            tags: vec![],
            episode_count: 0,
            score: String::new(),
            first_episode_id: String::new(),
            synopsis: None,
            upcoming: false,
        }
    }

    #[test]
    fn prioritize_keeps_the_requested_title_and_ranks_exact_first() {
        let rows = vec![
            card("1", "别的剧"),
            card("2", "重返1993 第二季"),
            card("3", "重返1993"),
        ];
        let ranked = prioritize(rows, "重返1993");
        // Bug 6: non-title-matching server hits are kept (Tier 4, server order)
        // instead of dropped, so the user still gets genre/trope results.
        assert_eq!(
            ranked.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
            vec!["3", "2", "1"]
        );
    }

    #[test]
    fn prioritize_leaves_latin_queries_to_the_server() {
        let rows = vec![card("1", "重返1993")];
        assert_eq!(prioritize(rows, "cs1993").len(), 1);
    }

    #[test]
    fn clean_title_drops_highlight_markup() {
        assert_eq!(clean_title("<em>重返</em> 1993"), "重返 1993");
    }
}
