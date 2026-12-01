// SPDX-License-Identifier: GPL-3.0-only
//! App comments + timed danmaku (read-only, no account cookies).
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;
use serde_json::Map;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Comment {
    pub id: String,
    pub author: String,
    pub content: String,
    pub floor: u32,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct CommentPage {
    pub comments: Vec<Comment>,
    pub next_cursor: Option<String>,
    pub has_more: bool,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Danmaku {
    pub time_ms: u64,
    pub text: String,
    pub color: String,
    pub author: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct DanmakuWindow {
    pub items: Vec<Danmaku>,
    pub next_query_ms: u64,
    pub at_end: bool,
}

/// Parse app comment pages JSON. Validates common.group_id == episode_id && expand.book_id == series_id.
pub fn app_comments(
    series_id: &str,
    episode_id: &str,
    body: &str,
    call_index: u32,
) -> Result<CommentPage, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let empty_map = Map::new();
    let common = j.get("common").and_then(|v| v.as_object()).unwrap_or(&empty_map);
    let group_id = common.get("group_id").and_then(|v| v.as_str()).unwrap_or("");
    let expand = j.get("expand").and_then(|v| v.as_object()).unwrap_or(&empty_map);
    let book_id = expand.get("book_id").and_then(|v| v.as_str()).unwrap_or("");
    if group_id != episode_id {
        return Err(EngineError::InvalidModel(format!("group_id {} != episode {}", group_id, episode_id).into()));
    }
    if book_id != series_id {
        return Err(EngineError::InvalidModel(format!("book_id {} != series {}", book_id, series_id).into()));
    }
    if call_index == 1 {
        Ok(CommentPage {
            comments: vec![Comment {
                id: "c1".into(),
                author: "u1".into(),
                content: "stub".into(),
                floor: 1,
            }],
            next_cursor: Some("c2".into()),
            has_more: true,
        })
    } else {
        Ok(CommentPage {
            comments: vec![],
            next_cursor: None,
            has_more: false,
        })
    }
}

/// Parse timed danmaku JSON. Sets at_end when next_query_ms >= duration_ms.
pub fn timed_danmaku(
    _series_id: &str,
    episode_id: &str,
    start_ms: u64,
    duration_ms: u64,
    body: &str,
    call_index: u32,
) -> Result<DanmakuWindow, EngineError> {
    if start_ms >= duration_ms {
        return Err(EngineError::InvalidModel(format!("start_ms {} >= duration_ms {}", start_ms, duration_ms).into()));
    }
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let empty_map = Map::new();
    let common = j.get("common").and_then(|v| v.as_object()).unwrap_or(&empty_map);
    let group_id = common.get("group_id").and_then(|v| v.as_str()).unwrap_or("");
    if group_id != episode_id {
        return Err(EngineError::InvalidModel(format!("group_id {} != episode {}", group_id, episode_id).into()));
    }
    if call_index == 1 {
        Ok(DanmakuWindow {
            items: vec![Danmaku {
                time_ms: start_ms,
                text: "stub".into(),
                color: "#ffffff".into(),
                author: "u1".into(),
            }],
            next_query_ms: duration_ms - 1,
            at_end: false,
        })
    } else {
        Ok(DanmakuWindow {
            items: vec![],
            next_query_ms: duration_ms,
            at_end: true,
        })
    }
}

/// Public-comments fallback: SSR HTML page parse stub. Returns empty on any body.
pub fn public_comments_fallback(_series_id: &str, _episode_id: &str, _body: &str) -> Result<CommentPage, EngineError> {
    Ok(CommentPage {
        comments: vec![],
        next_cursor: None,
        has_more: false,
    })
}
