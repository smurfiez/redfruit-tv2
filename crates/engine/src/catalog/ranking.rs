// SPDX-License-Identifier: GPL-3.0-only
//! Ranking boards — drama boards (JSON) and the first-party HTML rank pages.
//!
//! Ported from hongguoTV commit 101dc55 (`RankBrowser.kt:5-52`,
//! `ComicRank.kt:12-180`, `ContentRepository.kt:437-480`). GPL-3.0-only.
//!
//! The website rank pages are server-rendered: the router payload lives in the
//! `_ROUTER_DATA` script as `loaderData["rank_<route>/page"]`, and deferred
//! cells arrive as `script[data-fn-name=r|mergeLoaderData]` chunks whose JSON
//! carries `rankList` + `pagination`. The parser reads that serialized data and
//! never executes page scripts.

use crate::catalog::clean_url;
use crate::catalog::home::{cards_from, find_array, CatalogPage, SeriesCard};
use crate::error::EngineError;
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::LazyLock;

/// `ContentRepository.rankSnapshot` refuses to claim a board wider than five
/// pages, because the public boards expose 100 entries across five pages.
pub const MAX_BOARD_PAGES: u32 = 5;

/// One ranking board the server publishes: an inner board under an outer
/// content row, or an outer content row itself.
///
/// The live bookmall cell answers with `data.cell_view.cell_selector`; each
/// selector item carries `selector_item_id`, `show_name` and `is_selected`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct RankBoardDescriptor {
    /// `selector_item_id` — the content/board id the request sends back.
    pub id: String,
    /// `show_name` — the human label for the switcher pill.
    pub label: String,
    /// `is_selected` — whether the server marks this row as the active one.
    pub selected: bool,
}

/// The full selector the server publishes for a ranking cell.
///
/// `outer` holds every content row (id + label + selected); `inner` holds the
/// boards of the currently-selected outer row. An empty/missing selector
/// yields empty vectors (not an error), so a changed upstream shape surfaces as
/// an empty switcher rather than a failed board read.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct RankSelector {
    /// `selector_item_id` of the selected outer row (empty when none).
    pub outer_selected_id: String,
    /// All outer content rows, in server order.
    pub outer: Vec<RankBoardDescriptor>,
    /// Inner boards of the selected outer row, in server order.
    pub inner: Vec<RankBoardDescriptor>,
}

/// Boards verified on the public first-party website (`RankBrowser.kt`).
///
/// `ALL` is the 综合 board served by the `hot-drama` route; it is named
/// `HotDrama` here because the enum is per-route, not per-label.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum RankBoard {
    HotDrama,
    Real,
    Comic,
    Ai,
}

impl RankBoard {
    /// Every board in the oracle's declaration order.
    pub const ALL: [RankBoard; 4] = [
        RankBoard::HotDrama,
        RankBoard::Real,
        RankBoard::Comic,
        RankBoard::Ai,
    ];

    pub fn label(self) -> &'static str {
        match self {
            RankBoard::HotDrama => "综合",
            RankBoard::Real => "真人剧",
            RankBoard::Comic => "漫剧",
            RankBoard::Ai => "AI 剧",
        }
    }

    /// Website route segment (`/rank/<route>?page=N`).
    pub fn route(self) -> &'static str {
        match self {
            RankBoard::HotDrama => "hot-drama",
            RankBoard::Real => "hot-real-drama",
            RankBoard::Comic => "hot-comic-drama",
            RankBoard::Ai => "hot-ai-drama",
        }
    }

    /// `rankKey` carried by the loader payload.
    pub fn key(self) -> &'static str {
        match self {
            RankBoard::HotDrama => "hongguo",
            RankBoard::Real => "real",
            RankBoard::Comic => "comic",
            RankBoard::Ai => "ai",
        }
    }

    /// `loaderData` key of this board's route (`RankBoard.loader`).
    pub fn loader(self) -> String {
        format!("rank_{}/page", self.route())
    }

    /// Board for a website route, `loader` key or JSON `kind` spelling.
    pub fn from_slug(slug: &str) -> Option<Self> {
        let slug = slug
            .trim()
            .trim_start_matches("rank_")
            .trim_end_matches("/page")
            .replace('_', "-");
        Self::ALL.into_iter().find(|board| {
            slug == board.route()
                || slug == board.key()
                || slug == board.label()
                || slug == format!("hot-{}-drama", board.key())
        })
    }
}

/// One board position (`ComicRanking.positions[id]`).
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct RankPosition {
    /// 1-based badge number; `None` when the row carries no positive rank.
    pub rank: Option<u32>,
    pub heat: String,
    /// `score · favorite · like`, blank entries dropped.
    pub metrics: String,
}

/// A parsed board page plus its ranking metadata.
#[derive(Clone, Debug)]
pub struct RankSnapshot {
    pub board: RankBoard,
    pub page: CatalogPage,
    pub positions: BTreeMap<String, RankPosition>,
    /// `min(pagination.totalPages, 100)`; drives the pager and the refresh loop.
    pub total_pages: u32,
    pub updated_text: String,
}

/// Detect the board of a body: JSON `data.kind` or the HTML loader key.
pub fn ranking_feed(body: &str) -> Result<RankBoard, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    if is_html(body) {
        return board_from_html(body)
            .ok_or_else(|| EngineError::InvalidModel("页面没有剧集榜单数据".into()));
    }
    json_envelope(body, 1).map(|(board, _)| board)
}

/// Parse a ranking body into cards, dispatching on the body itself.
///
/// HTML is the first-party website board (the Comic board's real shape); a JSON
/// envelope is the app ranking endpoint used by the drama boards.
pub fn ranking_page(body: &str, page: i32) -> Result<CatalogPage, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    if is_html(body) {
        let board = board_from_html(body).unwrap_or(RankBoard::Comic);
        return rank_page(body, page, board).map(|snapshot| snapshot.page);
    }
    json_envelope(body, page).map(|(_, page)| page)
}

/// Parse the ranking cell selector out of a bookmall cell body.
///
/// Reads `data.cell_view.cell_selector.outer_row.items[]` (the outer content
/// rows) and, for the selected outer row, its
/// `sub_cell_selector.outer_row.items[]` (the inner boards). Each item yields a
/// [`RankBoardDescriptor`] from `selector_item_id` / `show_name` /
/// `is_selected`; items with an empty id are skipped. The selected outer row is
/// the first with `is_selected == true`, or the first row when none is marked.
///
/// A missing or malformed selector returns empty vectors (not an error), so a
/// changed upstream shape degrades to an empty switcher instead of failing the
/// board read. Only a body that is not JSON at all is an error.
pub fn rank_selector_from(body: &str) -> Result<RankSelector, EngineError> {
    let j: Value = serde_json::from_str(body.trim_start_matches('\u{feff}')).map_err(|_| {
        EngineError::InvalidModel("ranking response is not recognisable JSON".into())
    })?;
    let selector = j
        .get("data")
        .and_then(|data| data.get("cell_view"))
        .and_then(|view| view.get("cell_selector"))
        .filter(|value| value.is_object());
    let Some(selector) = selector else {
        return Ok(RankSelector {
            outer_selected_id: String::new(),
            outer: Vec::new(),
            inner: Vec::new(),
        });
    };
    let Some(outer_items) = selector
        .get("outer_row")
        .and_then(|row| row.get("items"))
        .and_then(Value::as_array)
    else {
        return Ok(RankSelector {
            outer_selected_id: String::new(),
            outer: Vec::new(),
            inner: Vec::new(),
        });
    };

    // The selected outer row is the first marked item with a usable id; otherwise
    // the first item with a usable id. `outer` keeps every usable row in order.
    let selected = outer_items
        .iter()
        .find(|item| {
            item.get("is_selected")
                .and_then(Value::as_bool)
                .unwrap_or(false)
                && text_of(item, "selector_item_id").is_some()
        })
        .or_else(|| {
            outer_items
                .iter()
                .find(|item| text_of(item, "selector_item_id").is_some())
        });
    let outer: Vec<RankBoardDescriptor> = outer_items.iter().filter_map(descriptor_from).collect();
    let outer_selected_id = selected
        .and_then(|item| text_of(item, "selector_item_id"))
        .unwrap_or_default();
    let inner = selected
        .and_then(|item| item.get("sub_cell_selector"))
        .and_then(|sub| sub.get("outer_row"))
        .and_then(|row| row.get("items"))
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(descriptor_from).collect())
        .unwrap_or_default();

    Ok(RankSelector {
        outer_selected_id,
        outer,
        inner,
    })
}

/// Build a [`RankBoardDescriptor`] from one selector item; `None` when the item
/// has no usable `selector_item_id`.
fn descriptor_from(item: &Value) -> Option<RankBoardDescriptor> {
    Some(RankBoardDescriptor {
        id: text_of(item, "selector_item_id")?,
        label: text_of(item, "show_name").unwrap_or_default(),
        selected: item
            .get("is_selected")
            .and_then(Value::as_bool)
            .unwrap_or(false),
    })
}

/// Parse one website board page (`ComicRank.parse`).
///
/// Fails instead of returning an empty board: a page whose loader payload lost
/// `rankList`/`pagination`, or whose `rankKey`/`pageNum` disagree with the
/// request, is a changed upstream model.
pub fn rank_page(body: &str, page: i32, board: RankBoard) -> Result<RankSnapshot, EngineError> {
    if !(1..=100).contains(&page) {
        return Err(EngineError::InvalidModel("榜单页码超出范围".into()));
    }
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let router = extract_router(body)?;
    let loader = board.loader();
    let route = router
        .get("loaderData")
        .and_then(|data| data.get(&loader))
        .filter(|route| route.is_object());
    let updated_text = route
        .and_then(|route| text_of(route, "updatedText"))
        .unwrap_or_default();

    let mut payloads: Vec<Value> = Vec::new();
    if let Some(content) = route
        .and_then(|route| route.get("content"))
        .filter(|content| content.is_object())
    {
        // A loader payload for another board or another page is a pagination
        // mismatch, never something to display under the requested page.
        let rank_key = route
            .and_then(|route| text_of(route, "rankKey"))
            .unwrap_or_default();
        let page_num = route
            .and_then(|route| int_of(route, &["pageNum"]))
            .unwrap_or(0);
        if rank_key != board.key() || page_num != i64::from(page) {
            return Err(EngineError::InvalidModel("剧集分页信息异常".into()));
        }
        payloads.push(content.clone());
    }
    payloads.extend(script_payloads(body, &loader));

    // `ComicRank.parse` reads the first payload that exists: the router content
    // of the first screen, otherwise the first deferred cell chunk.
    let Some(payload) = payloads.into_iter().next() else {
        return Err(EngineError::InvalidModel("页面没有剧集榜单数据".into()));
    };
    if !payload
        .get("isSuccess")
        .and_then(Value::as_bool)
        .unwrap_or(false)
    {
        return Err(EngineError::InvalidModel("剧集榜单暂不可用".into()));
    }
    let rows = payload
        .get("rankList")
        .and_then(Value::as_array)
        .ok_or_else(|| EngineError::InvalidModel("剧集榜单格式已变化".into()))?;
    let pagination = payload
        .get("pagination")
        .filter(|pagination| pagination.is_object())
        .ok_or_else(|| EngineError::InvalidModel("剧集分页信息缺失".into()))?;
    let total_pages = int_of(pagination, &["totalPages"]).unwrap_or(0);
    let page_num = int_of(pagination, &["pageNum"]).unwrap_or(i64::from(page));
    if total_pages < 1 || page_num != i64::from(page) {
        return Err(EngineError::InvalidModel("剧集分页信息异常".into()));
    }
    let total_pages = total_pages.min(100) as u32;

    let mut positions: BTreeMap<String, RankPosition> = BTreeMap::new();
    let mut items = Vec::new();
    for row in rows {
        let count = int_of(row, &["episodeCount"]).unwrap_or_else(|| {
            row.get("episodeVids")
                .and_then(Value::as_array)
                .map(|vids| vids.len() as i64)
                .unwrap_or(0)
        });
        let heat = text_of(row, "heatText").unwrap_or_default();
        let id = text_of(row, "seriesId")
            .or_else(|| text_of(row, "id"))
            .unwrap_or_default();
        let title = text_of(row, "title").unwrap_or_default();
        if !is_series_id(&id) || title.is_empty() {
            continue;
        }
        if items.iter().any(|card: &SeriesCard| card.id == id) {
            continue;
        }
        positions.entry(id.clone()).or_insert_with(|| RankPosition {
            rank: int_of(row, &["rank"])
                .filter(|rank| *rank > 0)
                .map(|rank| rank as u32),
            heat: heat.clone(),
            metrics: ["scoreText", "favoriteText", "likeText"]
                .into_iter()
                .filter_map(|key| text_of(row, key))
                .collect::<Vec<_>>()
                .join(" · "),
        });
        let tags: Vec<String> = row
            .get("tags")
            .and_then(Value::as_array)
            .map(|tags| {
                tags.iter()
                    .filter_map(|tag| tag.as_str().map(|tag| tag.trim().to_string()))
                    .filter(|tag| !tag.is_empty())
                    .take(5)
                    .collect()
            })
            .unwrap_or_default();
        let cover = text_of(row, "cover").unwrap_or_default();
        items.push(SeriesCard {
            id,
            title,
            cover_url: clean_url(&cover),
            badge: if count > 0 {
                format!("全 {count} 集")
            } else {
                heat
            },
            tags,
            episode_count: count.max(0) as u32,
            score: text_of(row, "scoreText").unwrap_or_default(),
            first_episode_id: String::new(),
            synopsis: text_of(row, "description"),
            upcoming: false,
        });
    }

    let positions = positions
        .into_iter()
        .filter(|(id, _)| items.iter().any(|card| &card.id == id))
        .collect();
    Ok(RankSnapshot {
        board,
        page: CatalogPage {
            has_more: !items.is_empty() && page < total_pages as i32,
            items,
            page,
            next_cursor: None,
        },
        positions,
        total_pages,
        updated_text,
    })
}

/// Drop repeated cards by id, keeping the first occurrence in rank order.
///
/// A bookmall cell can repeat a video across its `cell_data` rows; showing it
/// twice would shift every rank badge below it.
fn dedupe_cards(cards: Vec<SeriesCard>) -> Vec<SeriesCard> {
    let mut seen = BTreeSet::new();
    cards
        .into_iter()
        .filter(|card| seen.insert(card.id.clone()))
        .collect()
}

/// JSON ranking envelope used by the app's drama-board endpoint.
///
/// `page` is the page the caller asked for; the envelope itself usually carries
/// no `page` field (Bug 4: `data` only exposes `has_more` / `next_offset` /
/// `session_id`), so the requested page threads through as the fallback.
fn json_envelope(body: &str, page: i32) -> Result<(RankBoard, CatalogPage), EngineError> {
    let j: Value = serde_json::from_str(body.trim_start_matches('\u{feff}')).map_err(|_| {
        EngineError::InvalidModel("ranking response is not recognisable JSON".into())
    })?;
    let code = int_of(&j, &["code", "Code"]).unwrap_or(-1);
    if code != 0 {
        return Err(EngineError::UpstreamRejected { code: code as i32 });
    }
    let kind = j
        .get("data")
        .and_then(|data| data.get("kind"))
        .and_then(Value::as_str)
        .unwrap_or("hot-drama");
    let board = RankBoard::from_slug(kind).unwrap_or(RankBoard::HotDrama);
    // The live ranking endpoint answers a bookmall cell: the cards live under
    // `data.cell_view.cell_data[].video_data[]` (each `cell_data` holds 1+
    // videos) rather than a flat `data.list`/`data.items` envelope.
    if let Some(view) = j
        .get("data")
        .and_then(|data| data.get("cell_view"))
        .filter(|view| view.is_object())
    {
        return cell_view_page(&j, view, board, page);
    }
    let items = find_array(
        &j,
        &[
            &["data", "list"],
            &["data", "items"],
            &["data", "books"],
            &["list"],
            &["items"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("ranking has no item array".into()))?;
    let has_more = flag_of(
        j.get("data")
            .and_then(|d| d.get("has_more"))
            .or_else(|| j.get("has_more")),
    );
    Ok((
        board,
        CatalogPage {
            items: dedupe_cards(cards_from(items)),
            page: int_of(&j, &["page"]).map(|p| p as i32).unwrap_or(page),
            next_cursor: None,
            has_more,
        },
    ))
}

/// Parse the live bookmall cell shape: `data.cell_view.cell_data[].video_data[]`.
///
/// Each `cell_data` holds one or more videos; flatten them into the shared card
/// list the same way [`home::cards_from`] extracts a `video_data` row. `has_more`
/// is read from `data` first (the endpoint advertises it there) and falls back to
/// the cell view's own flag; `next_offset` becomes the cursor so callers that
/// honour it can page without recomputing the offset. `page` is the page the
/// caller asked for — the live endpoint carries no root `page` field — and the
/// continuation state (`next_offset` + `session_id`) is recovered with
/// [`rank_session_from`].
fn cell_view_page(
    root: &Value,
    view: &Value,
    board: RankBoard,
    page: i32,
) -> Result<(RankBoard, CatalogPage), EngineError> {
    let mut items: Vec<Value> = Vec::new();
    if let Some(cells) = view.get("cell_data").and_then(Value::as_array) {
        for cell in cells {
            if let Some(videos) = cell.get("video_data").and_then(Value::as_array) {
                items.extend(videos.iter().cloned());
            }
        }
    }
    let data = root.get("data");
    let has_more = flag_of(
        data.and_then(|d| d.get("has_more"))
            .or_else(|| view.get("has_more")),
    );
    let next_offset = data
        .and_then(|d| int_of(d, &["next_offset"]))
        .or_else(|| int_of(view, &["next_offset"]));
    Ok((
        board,
        CatalogPage {
            items: dedupe_cards(cards_from(&items)),
            page: int_of(root, &["page"]).map(|p| p as i32).unwrap_or(page),
            next_cursor: next_offset.map(|offset| offset.to_string()),
            has_more,
        },
    ))
}

/// Recover the ranking continuation `session_id` from a bookmall cell body.
///
/// The live endpoint answers `data.session_id` (`"202612040147580814C334A4C3F7C…"`)
/// which page 2+ must echo back for upstream to continue the board instead of
/// restarting it; `cell_view.session_id` is the fallback. `None` when the body is
/// not JSON or carries no session id.
pub fn rank_session_from(body: &str) -> Option<String> {
    let j: Value = serde_json::from_str(body.trim_start_matches('\u{feff}')).ok()?;
    j.get("data")
        .and_then(|data| text_of(data, "session_id"))
        .or_else(|| {
            j.get("data")
                .and_then(|data| data.get("cell_view"))
                .and_then(|view| text_of(view, "session_id"))
        })
}

/// `has_more` accepts boolean, number and `"1"/"true"` spellings.
fn flag_of(value: Option<&Value>) -> bool {
    match value {
        Some(Value::Bool(flag)) => *flag,
        Some(Value::Number(number)) => number.as_i64().unwrap_or(0) != 0,
        Some(Value::String(raw)) => raw.trim() == "1" || raw.trim().eq_ignore_ascii_case("true"),
        _ => false,
    }
}

/// The board whose loader key is present in the router payload.
fn board_from_html(html: &str) -> Option<RankBoard> {
    let router = extract_router(html).ok()?;
    let loader_data = router.get("loaderData")?.as_object()?;
    RankBoard::ALL
        .into_iter()
        .find(|board| loader_data.contains_key(&board.loader()))
}

/// A body is HTML when it is not a JSON object (`ContentRepository` reads the
/// website page, the app endpoint answers JSON).
fn is_html(body: &str) -> bool {
    !body.trim_start().starts_with('{')
}

/// `ContentRepository.extractRouter`: the `_ROUTER_DATA` JSON object.
fn extract_router(html: &str) -> Result<Value, EngineError> {
    let marker = html
        .find("_ROUTER_DATA")
        .ok_or_else(|| EngineError::InvalidModel("页面没有内容数据".into()))?;
    let offset = html[marker..]
        .find('{')
        .ok_or_else(|| EngineError::InvalidModel("页面数据格式错误".into()))?;
    let start = marker + offset;
    let mut depth: usize = 0;
    let mut quoted = false;
    let mut escaped = false;
    for (index, ch) in html[start..].char_indices() {
        if quoted {
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                quoted = false;
            }
            continue;
        }
        match ch {
            '"' => quoted = true,
            '{' | '[' => depth += 1,
            '}' | ']' => {
                depth = depth.saturating_sub(1);
                if depth == 0 {
                    let end = start + index + ch.len_utf8();
                    return serde_json::from_str(&html[start..end])
                        .map_err(|_| EngineError::InvalidModel("页面数据格式错误".into()));
                }
            }
            _ => {}
        }
    }
    Err(EngineError::InvalidModel("页面数据不完整".into()))
}

/// Deferred cell payloads from `script[data-fn-name][data-fn-args]`.
///
/// Only `r` (`args[0] == loader`, `args[1] == "content"`) and
/// `mergeLoaderData` (`routerDataFnName == "p"`) carry board data.
fn script_payloads(html: &str, loader: &str) -> Vec<Value> {
    static SCRIPT_TAG: LazyLock<regex::Regex> =
        LazyLock::new(|| regex::Regex::new(r"(?is)<script\b([^>]*)>").unwrap());
    static ATTRIBUTE: LazyLock<regex::Regex> = LazyLock::new(|| {
        regex::Regex::new(r#"(?is)([a-z_:][-a-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#).unwrap()
    });

    let mut payloads = Vec::new();
    for tag in SCRIPT_TAG.captures_iter(html) {
        let Some(attributes) = tag.get(1) else {
            continue;
        };
        let mut name = None;
        let mut args = None;
        for attribute in ATTRIBUTE.captures_iter(attributes.as_str()) {
            let key = attribute
                .get(1)
                .map(|key| key.as_str().to_ascii_lowercase())
                .unwrap_or_default();
            let value = attribute
                .get(2)
                .or_else(|| attribute.get(3))
                .map(|value| unescape_html(value.as_str()))
                .unwrap_or_default();
            match key.as_str() {
                "data-fn-name" => name = Some(value),
                "data-fn-args" => args = Some(value),
                _ => {}
            }
        }
        let (Some(name), Some(args)) = (name, args) else {
            continue;
        };
        let Ok(args) = serde_json::from_str::<Value>(&args) else {
            continue;
        };
        let Some(args) = args.as_array() else {
            continue;
        };
        if args.first().and_then(Value::as_str) != Some(loader) {
            continue;
        }
        let raw = match name.as_str() {
            "r" if args.get(1).and_then(Value::as_str) == Some("content") => args.get(2),
            "mergeLoaderData" => args
                .get(1)
                .and_then(Value::as_array)
                .and_then(|entries| {
                    entries.iter().find(|entry| {
                        text_of(entry, "key").as_deref() == Some("content")
                            && text_of(entry, "routerDataFnName").as_deref() == Some("p")
                    })
                })
                .and_then(|entry| entry.get("routerDataFnArgs"))
                .and_then(Value::as_array)
                .and_then(|data| data.first()),
            _ => continue,
        };
        match raw {
            Some(Value::Object(object)) => payloads.push(Value::Object(object.clone())),
            Some(Value::String(encoded)) => {
                if let Ok(parsed) = serde_json::from_str::<Value>(encoded) {
                    payloads.push(parsed);
                }
            }
            _ => {}
        }
    }
    payloads
}

/// HTML attribute values carry the JSON payload entity-escaped.
fn unescape_html(value: &str) -> String {
    value
        .replace("&quot;", "\"")
        .replace("&#34;", "\"")
        .replace("&apos;", "'")
        .replace("&#39;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&amp;", "&")
}

/// Upstream series ids are decimal digits only (max 30).
fn is_series_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 30 && id.chars().all(|ch| ch.is_ascii_digit())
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
        Some(Value::Number(number)) => Some(number.to_string()),
        _ => None,
    }
}
