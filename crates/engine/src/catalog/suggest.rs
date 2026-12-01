// SPDX-License-Identifier: GPL-3.0-only
//! Autocomplete suggestion terms.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::catalog::home::find_array;
use crate::error::EngineError;

/// Parse suggestion terms from an upstream body.
///
/// Accepts the spellings the autocomplete endpoint uses (`suggest_words`,
/// `words`, `list`) and both bare strings and `{ term | word | text }` objects.
/// A body with no recognisable term array is an explicit error: an empty
/// suggestion list must mean "upstream had no terms".
pub fn suggest_from(body: &str) -> Result<Vec<String>, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let terms = find_array(
        &j,
        &[
            &["data", "suggest_words"],
            &["data", "words"],
            &["data", "list"],
            &["suggest_words"],
            &["words"],
            &["list"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("suggest has no term array".into()))?;

    let mut out = Vec::new();
    for term in terms {
        let text = term
            .as_str()
            .or_else(|| term.get("term").and_then(|v| v.as_str()))
            .or_else(|| term.get("word").and_then(|v| v.as_str()))
            .or_else(|| term.get("text").and_then(|v| v.as_str()))
            .or_else(|| term.get("query").and_then(|v| v.as_str()));
        if let Some(text) = text {
            let text = text.trim();
            if !text.is_empty() && !out.iter().any(|seen| seen == text) {
                out.push(text.to_string());
            }
        }
    }
    Ok(out)
}

/// Suggestion terms for `query`.
///
/// Transport lives in the FFI adapter; the parser needs the response body.
pub fn suggest(_query: &str) -> Result<Vec<String>, EngineError> {
    Err(EngineError::InvalidModel(
        "suggest needs an upstream body — call suggest_from".into(),
    ))
}
