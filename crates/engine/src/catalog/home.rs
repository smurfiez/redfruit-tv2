// SPDX-License-Identifier: GPL-3.0-only
//! Home tab feed — category tabs, series cards, topic chips.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;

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

/// One card from one upstream item object.
pub fn card_from(v: &serde_json::Value) -> SeriesCard {
    let text = |k: &str| {
        v.get(k)
            .and_then(|x| x.as_str())
            .unwrap_or("")
            .to_string()
    };
    SeriesCard {
        id: text("id"),
        title: text("title"),
        cover_url: text("cover_url"),
        badge: text("badge"),
        tags: v
            .get("tags")
            .and_then(|x| x.as_array())
            .map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect())
            .unwrap_or_default(),
        episode_count: v.get("episode_count").and_then(|x| x.as_u64()).unwrap_or(0) as u32,
        score: text("score"),
        first_episode_id: text("first_episode_id"),
        synopsis: v.get("synopsis").and_then(|x| x.as_str()).map(String::from),
        upcoming: v.get("upcoming").and_then(|x| x.as_bool()).unwrap_or(false),
    }
}

/// Cards from an array of upstream item objects.
pub fn cards_from(items: &[serde_json::Value]) -> Vec<SeriesCard> {
    items.iter().map(card_from).collect()
}

/// First array found under a candidate path such as `["data", "list"]`.
pub fn find_array<'a>(value: &'a serde_json::Value, paths: &[&[&str]]) -> Option<&'a Vec<serde_json::Value>> {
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
pub fn home_feed(body: &str) -> Result<CatalogPage, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let items = find_array(&j, &[&["items"], &["data", "items"], &["data", "list"], &["data", "cells"]]);
    let items = items
        .ok_or_else(|| EngineError::InvalidModel("tab feed has no item array".into()))?;
    Ok(CatalogPage {
        items: cards_from(items),
        page: j.get("page").and_then(|v| v.as_i64()).unwrap_or(1) as i32,
        next_cursor: j
            .get("next_cursor")
            .or_else(|| j.get("data").and_then(|d| d.get("next_cursor")))
            .and_then(|v| v.as_str().map(String::from)),
        has_more: j
            .get("has_more")
            .or_else(|| j.get("data").and_then(|d| d.get("has_more")))
            .and_then(|v| v.as_bool())
            .unwrap_or(false),
    })
}

/// Parse the category/topic landpage into tabs.
///
/// The landpage carries category tabs with topic chips; both `name` and `label`
/// spellings appear upstream, so either is accepted.
pub fn categories_from(body: &str) -> Result<Vec<CategoryTab>, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let groups = find_array(
        &j,
        &[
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
            let id = group.get("id").and_then(|v| v.as_str())?.to_string();
            let label = group
                .get("label")
                .or_else(|| group.get("name"))
                .or_else(|| group.get("title"))
                .and_then(|v| v.as_str())
                .unwrap_or(&id)
                .to_string();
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
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let items = find_array(
        &j,
        &[
            &["data", "items"],
            &["data", "list"],
            &["items"],
            &["data", "cells"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("landpage feed has no item array".into()))?;
    Ok(CatalogPage {
        items: cards_from(items),
        page,
        next_cursor: j
            .get("data")
            .and_then(|d| d.get("next_cursor"))
            .or_else(|| j.get("next_cursor"))
            .and_then(|v| v.as_str().map(String::from)),
        has_more: j
            .get("data")
            .and_then(|d| d.get("has_more"))
            .or_else(|| j.get("has_more"))
            .and_then(|v| v.as_bool())
            .unwrap_or(false),
    })
}
