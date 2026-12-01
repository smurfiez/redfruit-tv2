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

/// Parse a tab feed JSON body into a `CatalogPage`.
pub fn home_feed(body: &str) -> Result<CatalogPage, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let items: Vec<SeriesCard> = j.get("items")
        .and_then(|v| v.as_array())
        .map(|a| a.iter().map(|v| {
            SeriesCard {
                id: v.get("id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                title: v.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                cover_url: v.get("cover_url").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                badge: v.get("badge").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                tags: v.get("tags").and_then(|x| x.as_array()).map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect()).unwrap_or_default(),
                episode_count: v.get("episode_count").and_then(|x| x.as_u64()).unwrap_or(0) as u32,
                score: v.get("score").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                first_episode_id: v.get("first_episode_id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                synopsis: v.get("synopsis").and_then(|x| x.as_str()).map(String::from),
                upcoming: v.get("upcoming").and_then(|x| x.as_bool()).unwrap_or(false),
            }
        }).collect())
        .unwrap_or_default();
    Ok(CatalogPage {
        items,
        page: j.get("page").and_then(|v| v.as_i64()).unwrap_or(1) as i32,
        next_cursor: j.get("next_cursor").and_then(|v| v.as_str()).map(String::from),
        has_more: j.get("has_more").and_then(|v| v.as_bool()).unwrap_or(false),
    })
}
