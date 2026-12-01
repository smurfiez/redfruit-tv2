// SPDX-License-Identifier: GPL-3.0-only
//! Search and autocomplete suggestions.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::catalog::home::{CatalogPage, SeriesCard};
use crate::error::EngineError;

/// Parse a search result JSON body. Returns a CatalogPage stub.
pub fn search_feed(body: &str) -> Result<CatalogPage, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let items: Vec<SeriesCard> = j.get("data")
        .and_then(|v| v.get("list"))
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
                synopsis: None,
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
