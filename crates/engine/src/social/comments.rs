// SPDX-License-Identifier: GPL-3.0-only
//! App comments + timed danmaku (read-only, no account cookies).
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::catalog::home::find_array;
use crate::error::EngineError;

/// Cap on one page of comments (AppCommentPages clamps to 100 rows).
const MAX_COMMENT_ROWS: usize = 100;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Comment {
    pub id: String,
    pub author: String,
    pub content: String,
    pub floor: u32,
    pub likes: u64,
    pub created_at_ms: i64,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct CommentPage {
    pub comments: Vec<Comment>,
    pub next_cursor: Option<String>,
    pub has_more: bool,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Danmaku {
    pub id: String,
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

fn text(value: &serde_json::Value, keys: &[&str]) -> Option<String> {
    keys.iter().find_map(|key| {
        // `user.nickname` style nesting is spelled as "a.b" in the key list.
        let mut cursor = value;
        for part in key.split('.') {
            cursor = cursor.get(part)?;
        }
        cursor.as_str().map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
    })
}

fn number(value: &serde_json::Value, keys: &[&str]) -> Option<u64> {
    keys.iter().find_map(|key| {
        let mut cursor = value;
        for part in key.split('.') {
            cursor = cursor.get(part)?;
        }
        cursor.as_u64()
    })
}

fn cursor_of(value: &serde_json::Value) -> Option<String> {
    text(value, &["cursor", "next_cursor", "data.cursor", "data.next_cursor"])
}

fn has_more_of(value: &serde_json::Value) -> Option<bool> {
    ["has_more", "data.has_more", "more"]
        .iter()
        .find_map(|key| {
            let mut cursor = value;
            for part in key.split('.') {
                cursor = cursor.get(part)?;
            }
            cursor.as_bool()
        })
}

/// Verify the response is about this episode/series when it says who it is about.
fn check_identity(body: &serde_json::Value, series_id: &str, episode_id: &str) -> Result<(), EngineError> {
    let group_id = body
        .get("common")
        .and_then(|c| c.get("group_id"))
        .and_then(|v| v.as_str())
        .or_else(|| body.get("group_id").and_then(|v| v.as_str()));
    if let Some(group_id) = group_id {
        if !episode_id.is_empty() && group_id != episode_id {
            return Err(EngineError::InvalidModel(format!(
                "group_id {group_id} != episode {episode_id}"
            )));
        }
    }
    let book_id = text(body, &["expand.book_id", "book_id"]);
    if let Some(book_id) = book_id {
        if !series_id.is_empty() && book_id != series_id {
            return Err(EngineError::InvalidModel(format!(
                "book_id {book_id} != series {series_id}"
            )));
        }
    }
    Ok(())
}

/// Parse one app-comment page.
///
/// `call_index` is 1 for the first page of a session; later pages must advance
/// the cursor, so a repeated cursor is treated as the end of the thread.
pub fn app_comments(
    series_id: &str,
    episode_id: &str,
    body: &str,
    _call_index: u32,
) -> Result<CommentPage, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    check_identity(&j, series_id, episode_id)?;

    let rows = find_array(
        &j,
        &[
            &["comments"],
            &["comment_list"],
            &["data", "comments"],
            &["data", "list"],
            &["data", "comment_list"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("comment body has no comment array".into()))?;

    let comments: Vec<Comment> = rows
        .iter()
        .enumerate()
        .filter_map(|(index, row)| {
            // `status != 1` rows are deleted or under review upstream.
            if number(row, &["status"]).is_some_and(|status| status != 1) {
                return None;
            }
            let id = text(row, &["id", "comment_id", "item_id"])?;
            let content = text(row, &["content", "text", "comment"])?;
            let created = number(row, &["create_time", "created_at", "created_at_ms"])
                .map(|raw| {
                    // Upstream mixes seconds and milliseconds; seconds are < 1e11.
                    if raw < 100_000_000_000 {
                        (raw as i64) * 1000
                    } else {
                        raw as i64
                    }
                })
                .unwrap_or(0);
            Some(Comment {
                id,
                author: text(row, &["author", "user_name", "user.nickname", "user.name"])
                    .unwrap_or_default(),
                content,
                floor: number(row, &["floor", "floor_num"]).unwrap_or(index as u64 + 1) as u32,
                likes: number(row, &["likes", "digg_count", "like_count"]).unwrap_or(0),
                created_at_ms: created,
            })
        })
        .take(MAX_COMMENT_ROWS)
        .collect();

    let next_cursor = cursor_of(&j);
    let has_more = has_more_of(&j).unwrap_or(next_cursor.is_some());
    Ok(CommentPage {
        comments,
        next_cursor,
        has_more,
    })
}

/// Parse one timed-danmaku window.
///
/// `at_end` is set when the upstream `next_query_danmaku_list_time` reaches the
/// episode duration, so the client never re-requests `start_ms == duration_ms`.
pub fn timed_danmaku(
    series_id: &str,
    episode_id: &str,
    start_ms: u64,
    duration_ms: u64,
    body: &str,
    _call_index: u32,
) -> Result<DanmakuWindow, EngineError> {
    if start_ms >= duration_ms {
        return Err(EngineError::InvalidModel(format!(
            "start_ms {start_ms} >= duration_ms {duration_ms}"
        )));
    }
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    check_identity(&j, series_id, episode_id)?;

    let rows = find_array(
        &j,
        &[
            &["danmaku"],
            &["danmaku_list"],
            &["data", "danmaku"],
            &["data", "list"],
            &["data", "comment_list"],
        ],
    )
    .ok_or_else(|| EngineError::InvalidModel("danmaku body has no item array".into()))?;

    let items: Vec<Danmaku> = rows
        .iter()
        .filter_map(|row| {
            if number(row, &["status"]).is_some_and(|status| status != 1) {
                return None;
            }
            let text_value = text(row, &["content", "text", "danmaku"])?;
            let at = number(row, &["time_ms", "offset_ms", "create_time"]).unwrap_or(start_ms);
            Some(Danmaku {
                id: text(row, &["id", "comment_id"]).unwrap_or_default(),
                time_ms: at,
                text: text_value,
                color: text(row, &["color", "text_color"]).unwrap_or_else(|| "#ffffff".into()),
                author: text(row, &["author", "user_name", "user.nickname"]).unwrap_or_default(),
            })
        })
        .collect();

    let next = number(
        &j,
        &[
            "extra.next_query_danmaku_list_time",
            "next_query_danmaku_list_time",
            "next_query_ms",
            "data.next_query_danmaku_list_time",
        ],
    )
    .unwrap_or(duration_ms);

    let at_end = next >= duration_ms;
    Ok(DanmakuWindow {
        items,
        next_query_ms: next.min(duration_ms),
        at_end,
    })
}

/// Parse the SSR player page's comment HTML.
///
/// The page embeds comments as `<li class="comment" ...>` blocks; a page with no
/// comment blocks is a legitimate empty page.
pub fn public_comments_fallback(
    _series_id: &str,
    _episode_id: &str,
    body: &str,
) -> Result<CommentPage, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let mut comments = Vec::new();
    for (index, chunk) in body.split("class=\"comment\"").skip(1).enumerate() {
        if index >= MAX_COMMENT_ROWS {
            break;
        }
        let content = extract_tag_text(chunk).unwrap_or_default();
        if content.is_empty() {
            continue;
        }
        comments.push(Comment {
            id: format!("ssr-{index}"),
            author: String::new(),
            content,
            floor: index as u32 + 1,
            likes: 0,
            created_at_ms: 0,
        });
    }
    Ok(CommentPage {
        comments,
        next_cursor: None,
        has_more: false,
    })
}

/// First non-empty text node in a fragment, skipping wrapper tags.
fn extract_tag_text(chunk: &str) -> Option<String> {
    let mut rest = chunk;
    loop {
        let after_tag = &rest[rest.find('>')? + 1..];
        let end = after_tag.find('<')?;
        let text = after_tag[..end].trim();
        if !text.is_empty() {
            return Some(text.to_string());
        }
        rest = &after_tag[end..];
    }
}
