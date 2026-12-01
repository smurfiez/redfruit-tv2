// SPDX-License-Identifier: GPL-3.0-only
//! Ranking boards — drama + comic/manga HTML ranks.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct RankBoard {
    pub kind: String,
    pub columns: Vec<String>,
}

/// Parse a ranking feed body. Returns a RankBoard stub.
pub fn ranking_feed(body: &str) -> Result<RankBoard, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let kind = j.get("data").and_then(|v| v.as_object()).and_then(|o| o.get("kind")).and_then(|v| v.as_str()).unwrap_or("hot_drama").to_string();
    Ok(RankBoard { kind, columns: vec![] })
}
