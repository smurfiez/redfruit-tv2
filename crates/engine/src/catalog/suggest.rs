// SPDX-License-Identifier: GPL-3.0-only
//! Search autocomplete terms.
//!
//! Ported from hongguoTV commit 101dc55
//! (`ContentRepository.searchSuggestions`, `ContentRepository.kt:559-580`).
//! GPL-3.0-only.
//!
//! The website suggestion endpoint answers `{"suggest_list": [...]}` where each
//! row carries `name` and/or `display_words[]`. The first-party endpoint caps the
//! list at eight terms; blank rows and duplicates are dropped before the cap.

use crate::catalog::home::find_array;
use crate::error::EngineError;
use serde_json::Value;

/// `searchSuggestions`'s `count=8` and its post-filter `take(8)`.
pub const MAX_SUGGESTIONS: usize = 8;

/// `require(clean.length <= 80)`.
pub const MAX_QUERY_CHARS: usize = 80;

/// Website autocomplete path (`$site/incent_resource/suggestion`).
pub const SUGGESTION_PATH: &str = "/incent_resource/suggestion";

/// Parse suggestion terms from an upstream body.
///
/// Accepts the website's `suggest_list` rows and the app endpoint's
/// `suggest_words` rows, each as `{name}` / `{display_words: [...]}` or a bare
/// string. Server order is kept; the result is capped at [`MAX_SUGGESTIONS`].
/// A body with no recognisable term array is an explicit error, so an empty
/// list always means "upstream had no terms".
pub fn suggest_from(body: &str) -> Result<Vec<String>, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let j: Value = serde_json::from_str(body.trim_start_matches('\u{feff}')).map_err(|_| {
        EngineError::InvalidModel("suggestion response is not recognisable JSON".into())
    })?;
    let terms = find_array(
        &j,
        &[
            &["suggest_list"],
            &["data", "suggest_list"],
            &["data", "suggest_words"],
            &["suggest_words"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("suggest has no term array".into()))?;

    let mut out: Vec<String> = Vec::new();
    for term in terms {
        let text = match term {
            Value::String(raw) => raw.trim().to_string(),
            other => other
                .get("name")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|name| !name.is_empty())
                .map(String::from)
                .or_else(|| {
                    // `display_words` is the highlight form; its first entry is the
                    // term when `name` is absent.
                    other
                        .get("display_words")
                        .and_then(Value::as_array)
                        .and_then(|words| words.first())
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .map(String::from)
                })
                .unwrap_or_default(),
        };
        if text.is_empty() || text.chars().count() > MAX_QUERY_CHARS {
            continue;
        }
        if !out.iter().any(|seen| seen == &text) {
            out.push(text);
        }
        if out.len() == MAX_SUGGESTIONS {
            break;
        }
    }
    Ok(out)
}

/// Request path for `query`, or `None` when no request may be issued.
///
/// `searchSuggestions` returns no terms for a blank query instead of calling
/// upstream, and rejects a query longer than 80 characters; both rules live
/// here so the transport only has to issue the request and hand the body to
/// [`suggest_from`].
pub fn suggest(query: &str) -> Result<Option<String>, EngineError> {
    let clean = query.trim();
    if clean.is_empty() {
        return Ok(None);
    }
    if clean.chars().count() > MAX_QUERY_CHARS {
        return Err(EngineError::InvalidModel(
            "suggestion query is longer than 80 characters".into(),
        ));
    }
    Ok(Some(format!(
        "{SUGGESTION_PATH}?app_id=8662&query={}&count={MAX_SUGGESTIONS}",
        urlencoding::encode(clean)
    )))
}
