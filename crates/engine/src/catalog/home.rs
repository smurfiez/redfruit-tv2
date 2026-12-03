// SPDX-License-Identifier: GPL-3.0-only
//! Home tab feed — category tabs, series cards, topic chips.
//!
//! Ported from hongguoTV commit 101dc55 (`RecommendationFeed.kt:200-563`, the
//! `ContentRepository.kt:412-430` card mapper and `DiscoveryFilters.kt`).
//! GPL-3.0-only.
//!
//! The official feed is not a flat item list: the tab selected by
//! `tab_type == "16"` lives in `data.tab_item[]`, cards live in
//! `tab.cell_data[].cell_data[].video_data[]`, and each card may wrap the real
//! row in `video_detail`. After the first screen the feed switches from the tab
//! endpoint to the cell continuation endpoint (`cell/change/v1`), whose body
//! only carries `data.cell_view`; [`home_cell_feed`] normalises that shape onto
//! the tab model exactly like `RecommendationFeed.parseCell`.

use crate::catalog::clean_url;
use crate::error::EngineError;
use serde_json::Value;
use std::sync::LazyLock;

/// `RecommendationFeed.page`: initial screen of the mall tab.
pub const TAB_PATH: &str = "/reading/bookapi/bookmall/tab/v1/";

/// `RecommendationFeed.parseCell`: continuation of the single-column feed.
pub const CELL_CHANGE_PATH: &str = "/reading/bookapi/bookmall/cell/change/v1/";

/// `tab_type` of the short-drama column inside the mall tab.
pub const TAB_TYPE: &str = "16";

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct CatalogPage {
    pub items: Vec<SeriesCard>,
    pub page: i32,
    pub next_cursor: Option<String>,
    pub has_more: bool,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct CategoryTab {
    pub id: String,
    pub label: String,
    pub topics: Vec<TopicChip>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct TopicChip {
    pub id: String,
    pub label: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct SeriesCard {
    pub id: String,
    pub title: String,
    pub cover_url: String,
    pub badge: String,
    pub tags: Vec<String>,
    pub episode_count: u32,
    pub score: String,
    pub first_episode_id: String,
    pub synopsis: Option<String>,
    pub upcoming: bool,
}

/// Discover filter dimensions, in the order the upstream selector panel and
/// the UI present them. The Chinese labels are the ones shipped by
/// `DiscoveryFilters.kt`; the keys are the upstream `selector_rows[].type`.
pub const DISCOVER_FILTER_LABELS: [(&str, &str); 8] = [
    ("genre", "类型"),
    ("category_dim_theme", "主题"),
    ("category_dim_role", "设定"),
    ("category_dim_epoch", "背景"),
    ("sort", "推荐"),
    ("gender", "受众"),
    ("online_time", "时间"),
    ("creation_status", "状态"),
];

/// One selectable value inside a discover filter row (`selector_item_id` /
/// `show_name`).
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct DiscoverFilterOption {
    pub id: String,
    pub label: String,
}

/// One discover selector row: an upstream `type` plus its localized label and
/// the options it published on the first page.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct DiscoverFilterGroup {
    pub group_type: String,
    pub label: String,
    pub options: Vec<DiscoverFilterOption>,
}

/// A filtered discover page: cards plus the selector panel returned with the
/// first page (empty on continuations), with an opaque `offset:session` cursor.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct FilteredDiscoverPage {
    pub items: Vec<SeriesCard>,
    pub groups: Vec<DiscoverFilterGroup>,
    pub page: i32,
    pub next_cursor: Option<String>,
    pub has_more: bool,
}

/// Upstream selector ids and request values share the `[a-zA-Z0-9_-]{1,80}`
/// alphabet; anything else is dropped rather than reflected into a request.
pub(crate) fn valid_filter_option_id(value: &str) -> bool {
    (1..=80).contains(&value.len())
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct EpisodeRef {
    pub id: String,
    pub number: u32,
    pub title: String,
    pub duration_ms: Option<u64>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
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

/// Single-column continuation context (`RecommendationFeed.cellFlow`).
///
/// Only a server-acknowledged, fully identified context may be used; anything
/// else keeps the tab endpoint and its `offset` cursor.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CellFlow {
    pub cell_id: String,
    pub plan_id: String,
    pub version_tag: String,
}

/// Upstream series ids in the feed are decimal digits only (`[0-9]{1,24}`).
static FEED_ID: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^[0-9]{1,24}$").unwrap());

/// Episode ids are the broader `[0-9]{1,30}` space used everywhere else.
static EPISODE_ID: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^[0-9]{1,30}$").unwrap());

/// `cell_id` / `plan_id` are positive 64-bit decimal quantities.
static POSITIVE_ID: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^[1-9][0-9]{0,29}$").unwrap());

/// One card from one upstream item object.
///
/// Mirrors `ContentRepository.card`: a `video_data` wrapper is unwrapped, the
/// episode count falls back to `series_episode_info.episode_cnt`, tags fall back
/// to `category_list` and then to the `category_schema` genre list, and
/// `episode_right_text` overrides the generated badge.
pub fn card_from(v: &Value) -> SeriesCard {
    let o = v
        .get("video_data")
        .filter(|inner| inner.is_object())
        .unwrap_or(v);
    let text = |k: &str| text_of(o, &[k]).unwrap_or_default();
    let count = int_of(o, &["episode_cnt"])
        .or_else(|| {
            o.get("series_episode_info")
                .and_then(|info| int_of(info, &["episode_cnt"]))
        })
        .unwrap_or(0)
        .max(0);
    let mut tags: Vec<String> = o
        .get("tags")
        // `tags` may arrive as a comma-joined string in the App envelope; only
        // an array is a tag list, so a string must fall through to
        // `category_list` instead of ending the search.
        .filter(|tags| tags.is_array())
        .or_else(|| o.get("category_list").filter(|tags| tags.is_array()))
        .and_then(Value::as_array)
        .map(|rows| {
            rows.iter()
                .filter_map(|tag| match tag {
                    Value::String(name) => Some(name.trim().to_string()),
                    other => text_of(other, &["name"]),
                })
                .filter(|name| !name.is_empty())
                .take(5)
                .collect()
        })
        .unwrap_or_default();
    // The landpage envelope carries genres only inside `category_schema`, a
    // JSON-encoded array (or, in some envelopes, a direct array).
    if tags.is_empty() {
        tags = tags_from_category_schema(o);
    }
    let id = text("series_id");
    let id = if id.is_empty() {
        text_of(o, &["book_id", "id"])
            .or_else(|| text_of(v, &["id"]))
            .unwrap_or_default()
    } else {
        id
    };
    let title = text_of(o, &["series_name", "series_title"])
        .or_else(|| text_of(v, &["name", "title"]))
        .unwrap_or_default();
    let cover = text_of(o, &["series_cover", "cover", "cover_url"]).unwrap_or_default();
    let badge = text_of(o, &["episode_right_text"])
        .or_else(|| text_of(v, &["badge"]))
        .unwrap_or_else(|| {
            if count > 0 {
                format!("全 {count} 集")
            } else {
                String::new()
            }
        });
    let first = text_of(o, &["first_vid"])
        .or_else(|| trial_vid(o))
        .unwrap_or_default();
    SeriesCard {
        id,
        title,
        cover_url: clean_url(&cover),
        badge,
        tags,
        episode_count: count as u32,
        score: text_of(o, &["score"])
            .or_else(|| text_of(v, &["score"]))
            .unwrap_or_default(),
        first_episode_id: if EPISODE_ID.is_match(&first) {
            first
        } else {
            String::new()
        },
        synopsis: text_of(o, &["series_intro", "video_desc", "description"]),
        upcoming: v.get("upcoming").and_then(Value::as_bool).unwrap_or(false),
    }
}

/// Cards from an array of upstream item objects.
pub fn cards_from(items: &[Value]) -> Vec<SeriesCard> {
    items.iter().map(card_from).collect()
}

/// First array found under a candidate path such as `["data", "list"]`.
pub fn find_array<'a>(value: &'a Value, paths: &[&[&str]]) -> Option<&'a Vec<Value>> {
    for path in paths {
        let mut cursor = value;
        let mut ok = true;
        for key in *path {
            match cursor.get(*key) {
                Some(next) => cursor = next,
                None => {
                    ok = false;
                    break;
                }
            }
        }
        if ok {
            if let Some(items) = cursor.as_array() {
                return Some(items);
            }
        }
    }
    None
}

/// Parse a tab feed JSON body into a `CatalogPage`.
///
/// A body that carries `data.cell_view` is a `cell/change/v1` continuation and
/// is normalised onto the tab model first; the continuation endpoint answers on
/// page 1 of the standalone parse, [`home_cell_feed`] takes the real page.
pub fn home_feed(body: &str) -> Result<CatalogPage, EngineError> {
    let root = parse_body(body)?;
    home_page(&root, 1)
}

/// Parse a `cell/change/v1` continuation body for `page`.
///
/// `RecommendationFeed.parseCell` rebuilds a `tab_item` around `data.cell_view`
/// so the tab parser stays the single card source. A `cell_view` that already
/// carries `cell_data` is used as a cell, otherwise it is one card.
pub fn home_cell_feed(body: &str, page: i32) -> Result<CatalogPage, EngineError> {
    let root = parse_body(body)?;
    home_page(&root, page)
}

/// The continuation context advertised by a tab response, if any.
///
/// `RecommendationFeed.cellFlow` only accepts the context when the server marks
/// the column unlimited (`bottom_unlimited`) with `client_template == 7` and
/// every identifier is well formed; otherwise the tab endpoint keeps paginating.
pub fn cell_flow_from(body: &str) -> Option<CellFlow> {
    let root: Value = serde_json::from_str(body.trim()).ok()?;
    let tab = tab_item(&root)?;
    if !tab
        .get("bottom_unlimited")
        .and_then(Value::as_bool)
        .unwrap_or(false)
        || int_of(tab, &["client_template"]) != Some(7)
    {
        return None;
    }
    let cell_id = tab
        .get("cell_data")
        .and_then(Value::as_array)
        .and_then(|cells| cells.first())
        .map(|cell| {
            text_of(cell, &["cell_id_str"])
                .or_else(|| text_of(cell, &["cell_id"]))
                .unwrap_or_default()
        })
        .unwrap_or_default();
    let plan_id = text_of(tab, &["bookstore_id"]).unwrap_or_default();
    let version_tag = text_of(tab, &["version_tag"]).unwrap_or_default();
    if !POSITIVE_ID.is_match(&cell_id) || !POSITIVE_ID.is_match(&plan_id) {
        return None;
    }
    if !valid_marker(&version_tag) {
        return None;
    }
    Some(CellFlow {
        cell_id,
        plan_id,
        version_tag,
    })
}

/// Parse the category/topic landpage into tabs.
///
/// The landpage carries category tabs with topic chips; both `name` and `label`
/// spellings appear upstream, so either is accepted. The live category-front
/// endpoint (`/reading/bookapi/new_category/front/v1/`) nests the tabs under
/// `data.category_tab_config.tab_list[]` with numeric `category_tab` ids and
/// `tab_name` labels; that shape is read first, then the legacy envelopes.
pub fn categories_from(body: &str) -> Result<Vec<CategoryTab>, EngineError> {
    let j = parse_body(body)?;
    let groups = find_array(
        &j,
        &[
            &["data", "category_tab_config", "tab_list"],
            &["data", "categories"],
            &["data", "tabs"],
            &["categories"],
            &["tabs"],
            &["data", "list"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("landpage has no category list".into()))?;

    let tabs: Vec<CategoryTab> = groups
        .iter()
        .filter_map(|group| {
            let id = group
                .get("id")
                .and_then(scalar_text)
                .or_else(|| group.get("category_tab").and_then(scalar_text))
                .unwrap_or_default();
            if id.is_empty() {
                return None;
            }
            let label = group
                .get("label")
                .or_else(|| group.get("name"))
                .or_else(|| group.get("title"))
                .or_else(|| group.get("tab_name"))
                .and_then(scalar_text)
                .unwrap_or_else(|| id.clone());
            let topics = group
                .get("topics")
                .or_else(|| group.get("topic_list"))
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .filter_map(|topic| {
                            let id = topic.get("id").and_then(|v| v.as_str())?.to_string();
                            let label = topic
                                .get("label")
                                .or_else(|| topic.get("name"))
                                .and_then(|v| v.as_str())
                                .unwrap_or(&id)
                                .to_string();
                            Some(TopicChip { id, label })
                        })
                        .collect()
                })
                .unwrap_or_default();
            Some(CategoryTab { id, label, topics })
        })
        .collect();

    if tabs.is_empty() {
        return Err(EngineError::InvalidModel(
            "landpage categories have no ids".into(),
        ));
    }
    Ok(tabs)
}

/// Parse a category/topic landpage feed into cards.
pub fn discover_page(body: &str, page: i32) -> Result<CatalogPage, EngineError> {
    let j = parse_body(body)?;
    let items = find_array(
        &j,
        &[
            &["data", "items"],
            &["data", "list"],
            &["items"],
            &["data", "cells"],
            &["data", "video_data"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("landpage feed has no item array".into()))?;
    // The landpage feed repeats rows across cells and pages. Keep the first
    // occurrence of each id so the UI never renders the same card twice.
    let mut seen = std::collections::HashSet::new();
    let items = cards_from(items)
        .into_iter()
        .filter(|card| seen.insert(card.id.clone()))
        .collect();
    Ok(CatalogPage {
        items,
        page,
        next_cursor: text_of(&j, &["next_cursor", "next_offset"]).or_else(|| {
            j.get("data")
                .and_then(|data| text_of(data, &["next_cursor", "next_offset"]))
        }),
        has_more: flag_of(j.get("data").and_then(|d| d.get("has_more")))
            || flag_of(j.get("has_more")),
    })
}

/// Parse a selector-filtered landpage feed into cards, filter groups and a
/// pagination cursor. The selector panel is only present on the first page;
/// continuations answer with `data.video_data` and `req_type: only_content`.
///
/// `fallback_offset` / `fallback_session` come from the cursor the caller used:
/// a response that omits its own cursor still advances past the cards it just
/// returned, and keeps the session across pages.
pub fn filtered_discover_page(
    body: &str,
    page: i32,
    fallback_offset: i64,
    fallback_session: &str,
) -> Result<FilteredDiscoverPage, EngineError> {
    let j = parse_body(body)?;
    check_code(&j)?;
    let data = j.get("data");
    let raw_items = find_array(
        &j,
        &[
            &["data", "video_data"],
            &["data", "items"],
            &["data", "list"],
            &["data", "cells"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("filtered landpage feed has no item array".into()))?;
    let mut seen = std::collections::HashSet::new();
    let mut items = Vec::new();
    for raw in raw_items {
        let card = card_from(raw);
        if card.id.is_empty() || card.title.trim().is_empty() {
            continue;
        }
        if !seen.insert(card.id.clone()) {
            continue;
        }
        items.push(card);
    }

    let mut groups: Vec<DiscoverFilterGroup> = Vec::new();
    if let Some(rows) = data.and_then(|data| data.get("selector_rows")).and_then(Value::as_array) {
        for row in rows {
            let Some(group_type) = text_of(row, &["type"]) else {
                continue;
            };
            let Some((_, label)) = DISCOVER_FILTER_LABELS
                .iter()
                .find(|(key, _)| *key == group_type)
            else {
                continue;
            };
            if groups.iter().any(|group| group.group_type == group_type) {
                continue;
            }
            let mut options: Vec<DiscoverFilterOption> = Vec::new();
            if let Some(values) = row.get("items").and_then(Value::as_array) {
                for value in values {
                    let Some(id) = text_of(value, &["selector_item_id"]) else {
                        continue;
                    };
                    if !valid_filter_option_id(&id) {
                        continue;
                    }
                    let Some(name) = text_of(value, &["show_name"]) else {
                        continue;
                    };
                    if name.is_empty() || name.chars().count() > 40 {
                        continue;
                    }
                    if options.iter().any(|option| option.id == id) {
                        continue;
                    }
                    options.push(DiscoverFilterOption { id, label: name });
                    if options.len() == 128 {
                        break;
                    }
                }
            }
            groups.push(DiscoverFilterGroup {
                group_type,
                label: (*label).to_string(),
                options,
            });
        }
    }

    let has_more = flag_of(data.and_then(|data| data.get("has_more"))) && page < 100;
    let next_cursor = if has_more {
        let next_offset = data
            .and_then(|data| int_of(data, &["next_offset", "next_cursor"]))
            .unwrap_or(fallback_offset + items.len() as i64);
        let session = data
            .and_then(|data| text_of(data, &["session_id"]))
            .unwrap_or_else(|| fallback_session.to_string());
        Some(if session.is_empty() {
            next_offset.to_string()
        } else {
            format!("{next_offset}:{session}")
        })
    } else {
        None
    };

    Ok(FilteredDiscoverPage {
        items,
        groups,
        page,
        next_cursor,
        has_more,
    })
}

/// Parse a body, mapping failures on the shared error surface.
fn parse_body(body: &str) -> Result<Value, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    serde_json::from_str(body.trim_start_matches('\u{feff}'))
        .map_err(|_| EngineError::InvalidModel("feed response is not recognisable JSON".into()))
}

/// Enforce the upstream success code before any shape is trusted.
fn check_code(root: &Value) -> Result<(), EngineError> {
    let code = int_of(root, &["code", "Code"]).unwrap_or(-1);
    if code != 0 {
        return Err(EngineError::UpstreamRejected { code: code as i32 });
    }
    Ok(())
}

/// Normalise `data.cell_view`, then parse the tab model.
fn home_page(root: &Value, page: i32) -> Result<CatalogPage, EngineError> {
    check_code(root)?;
    if let Some(view) = root
        .get("data")
        .and_then(|data| data.get("cell_view"))
        .filter(|view| view.is_object())
    {
        let data = root.get("data").expect("checked above");
        let cell = if view.get("cell_data").is_some() {
            view.clone()
        } else {
            serde_json::json!({ "cell_data": [view] })
        };
        let tab = serde_json::json!({
            "tab_type": 16,
            "session_id": text_of(data, &["session_id"]).unwrap_or_default(),
            "cell_data": [cell],
        });
        let normalized = serde_json::json!({ "code": 0, "data": { "tab_item": [tab] } });
        return tab_page(&normalized, page);
    }
    tab_page(root, page)
}

/// `RecommendationFeed.parse`: cards from the `tab_type == 16` column.
fn tab_page(root: &Value, page: i32) -> Result<CatalogPage, EngineError> {
    let tab = tab_item(root)
        .ok_or_else(|| EngineError::InvalidModel("tab feed has no tab_item".into()))?;
    let session = text_of(tab, &["session_id"]).unwrap_or_default();
    if !valid_marker(&session) {
        return Err(EngineError::InvalidModel("推荐分页标记无效".into()));
    }

    let mut items: Vec<SeriesCard> = Vec::new();
    for row in video_rows(tab) {
        let id = text_of(row, &["series_id", "book_id"]).unwrap_or_default();
        let title = text_of(row, &["series_title", "book_name", "title"]).unwrap_or_default();
        // Ids that are not decimal digits, or rows without a title, are not
        // playable cards; the caller shows an explicit error when none survive.
        if !FEED_ID.is_match(&id) || title.is_empty() {
            continue;
        }
        if items.iter().any(|seen| seen.id == id) {
            continue;
        }
        let count = int_of(row, &["episode_cnt"]).unwrap_or(0).max(0);
        let cover = text_of(row, &["series_cover", "cover"]).unwrap_or_default();
        let synopsis = text_of(row, &["series_intro", "video_desc"]);
        // `video_list[vid_index == 1]` is the trial episode the carousel previews.
        let first = text_of(row, &["first_vid"])
            .or_else(|| trial_vid(row))
            .unwrap_or_default();
        let first_episode_id = if EPISODE_ID.is_match(&first) && count > 0 {
            first
        } else {
            String::new()
        };
        items.push(SeriesCard {
            id,
            title,
            cover_url: clean_url(&cover),
            badge: if count > 0 {
                format!("共 {count} 集")
            } else {
                String::new()
            },
            tags: Vec::new(),
            episode_count: count as u32,
            score: String::new(),
            first_episode_id,
            synopsis,
            upcoming: false,
        });
    }

    if items.is_empty() {
        return Err(EngineError::InvalidModel(
            "推荐未返回可播放的剧集，请刷新重试".into(),
        ));
    }
    // The feed is not a category paginator: live offsets keep answering new
    // cards even with `has_more` false/missing, so `has_more` stays true and the
    // caller converges on duplicate-only batches.
    Ok(CatalogPage {
        items,
        page,
        next_cursor: Some(session).filter(|session| !session.is_empty()),
        has_more: true,
    })
}

/// The short-drama column of the mall tab (`RecommendationFeed.parse`).
fn tab_item(root: &Value) -> Option<&Value> {
    root.get("data")?
        .get("tab_item")?
        .as_array()?
        .iter()
        .find(|tab| tab.get("tab_type").and_then(scalar_text).as_deref() == Some(TAB_TYPE))
}

/// `cell_data[].cell_data[].video_data[]`, with `video_detail` unwrapped.
fn video_rows(tab: &Value) -> Vec<&Value> {
    let mut rows = Vec::new();
    let Some(cells) = tab.get("cell_data").and_then(Value::as_array) else {
        return rows;
    };
    for cell in cells {
        let Some(cards) = cell.get("cell_data").and_then(Value::as_array) else {
            continue;
        };
        for card in cards {
            let Some(videos) = card.get("video_data").and_then(Value::as_array) else {
                continue;
            };
            for video in videos {
                rows.push(
                    video
                        .get("video_detail")
                        .filter(|d| d.is_object())
                        .unwrap_or(video),
                );
            }
        }
    }
    rows
}

/// The trial episode id from `video_list` (`vid_index == 1`).
fn trial_vid(row: &Value) -> Option<String> {
    row.get("video_list")?
        .as_array()?
        .iter()
        .find(|video| int_of(video, &["vid_index"]) == Some(1))
        .and_then(|video| text_of(video, &["vid"]))
}

/// Genre tags from `category_schema`: an array of `{"name": "..."}` objects,
/// either already decoded or embedded as a JSON string. Trimmed, deduplicated
/// in order and capped at six entries.
fn tags_from_category_schema(o: &Value) -> Vec<String> {
    let parsed;
    let arr = match o.get("category_schema") {
        Some(Value::Array(items)) => items,
        Some(Value::String(raw)) => {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                return Vec::new();
            }
            match serde_json::from_str::<Value>(trimmed) {
                Ok(Value::Array(items)) => {
                    parsed = items;
                    &parsed
                }
                _ => return Vec::new(),
            }
        }
        _ => return Vec::new(),
    };
    let mut out: Vec<String> = Vec::new();
    for entry in arr {
        if let Some(name) = text_of(entry, &["name"]) {
            let clean = name.trim().to_string();
            if !clean.is_empty() && !out.contains(&clean) {
                out.push(clean);
                if out.len() >= 6 {
                    break;
                }
            }
        }
    }
    out
}

/// `session_id` / `version_tag` are opaque but bounded and single-line.
fn valid_marker(value: &str) -> bool {
    value.len() <= 4096
        && !value
            .chars()
            .any(|ch| ch == '\r' || ch == '\n' || ch == '\u{0}')
}

/// Integer read from the first present key (org.json `optInt` semantics).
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

/// First non-blank trimmed string among `keys`.
fn text_of(value: &Value, keys: &[&str]) -> Option<String> {
    for key in keys {
        if let Some(text) = value.get(*key).and_then(scalar_text) {
            if !text.is_empty() {
                return Some(text);
            }
        }
    }
    None
}

/// A string or number rendered the way `JSONObject.str` renders it: numbers
/// (such as `tab_type: 16`) compare equal to their string spelling.
fn scalar_text(value: &Value) -> Option<String> {
    match value {
        Value::String(raw) => Some(raw.trim().to_string()),
        Value::Number(number) => Some(number.to_string()),
        _ => None,
    }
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
