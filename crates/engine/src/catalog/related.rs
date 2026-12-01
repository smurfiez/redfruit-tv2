// SPDX-License-Identifier: GPL-3.0-only
//! Related works — season-based ordering.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct RelatedWork {
    pub id: String,
    pub title: String,
    pub cover_url: String,
    pub season: u32,
}

/// Parse related works from a JSON body. Input is a JSON array of RelatedWork.
pub fn related_works(body: &str) -> Result<Vec<RelatedWork>, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let works: Vec<RelatedWork> = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    Ok(works)
}

/// Order related works by season, ascending.
pub fn order_by_season(works: Vec<RelatedWork>) -> Vec<RelatedWork> {
    let mut sorted = works;
    sorted.sort_by_key(|w| w.season);
    sorted
}
