// SPDX-License-Identifier: GPL-3.0-only
//! Ranking boards — drama + comic/manga HTML ranks.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::catalog::home::{cards_from, find_array, CatalogPage};
use crate::error::EngineError;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct RankBoard {
    pub kind: String,
    pub columns: Vec<String>,
}

/// Parse a ranking feed body into a `RankBoard` summary.
pub fn ranking_feed(body: &str) -> Result<RankBoard, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let kind = j
        .get("data")
        .and_then(|v| v.as_object())
        .and_then(|o| o.get("kind"))
        .and_then(|v| v.as_str())
        .unwrap_or("hot_drama")
        .to_string();
    Ok(RankBoard {
        kind,
        columns: vec![],
    })
}

/// Parse a ranking page into cards. Rank order is the upstream array order.
pub fn ranking_page(body: &str, page: i32) -> Result<CatalogPage, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("bad json".into()))?;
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
    let has_more = j
        .get("data")
        .and_then(|d| d.get("has_more"))
        .or_else(|| j.get("has_more"))
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    Ok(CatalogPage {
        items: cards_from(items),
        page,
        next_cursor: None,
        has_more,
    })
}
