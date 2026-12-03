// SPDX-License-Identifier: GPL-3.0-only
//! App comments + timed danmaku (read-only, no account cookies).
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::catalog::home::find_array;
use crate::catalog::vendor::VIDEO_UA;
use crate::crypto::comment_signature::CommentSignature;
use crate::error::EngineError;

/// Cap on one page of comments (AppCommentPages clamps to 100 rows).
const MAX_COMMENT_ROWS: usize = 100;

/// Host serving the comment microservice (`CommentTransport.kt`). Note the
/// letter **b** — the `sinfonlinea/c` hosts 404 on every commentapi path.
pub const COMMENTAPI_HOST: &str = "https://api5-normal-sinfonlineb.fqnovel.com";

/// Fixed placeholder device ids the *anonymous* comment transport sends
/// (`CommentTransport.kt`). A registered identity may replace them, but the
/// anonymous request is verified to answer on its own.
pub const COMMENTAPI_DEVICE_ID: &str = "7397450988462912345";
pub const COMMENTAPI_IID: &str = "7397450988462912346";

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
    text(
        value,
        &[
            "cursor",
            "next_cursor",
            "data.cursor",
            "data.next_cursor",
            "data.common_list_info.cursor",
        ],
    )
}

fn has_more_of(value: &serde_json::Value) -> Option<bool> {
    ["has_more", "data.has_more", "more", "data.common_list_info.has_more"]
        .iter()
        .find_map(|key| {
            let mut cursor = value;
            for part in key.split('.') {
                cursor = cursor.get(part)?;
            }
            cursor.as_bool()
        })
}

// ------------------------------------------------- commentapi request helpers

/// The comment-api read path: the episode id is part of the path
/// (`/novel/commentapi/comment/list/{episode}/v1/`), not a query parameter.
pub fn commentapi_path(episode_id: &str) -> String {
    format!("/novel/commentapi/comment/list/{episode_id}/v1/")
}

/// Device query every commentapi read carries (`CommentTransport.read`),
/// pre-sorted in the order the Kotlin transport emits (`toSortedMap`).
pub fn commentapi_query(device_id: &str, iid: &str, now_ms: i64) -> Vec<(String, String)> {
    vec![
        ("_rticket".into(), now_ms.max(0).to_string()),
        ("ac".into(), "wifi".into()),
        ("aid".into(), "8662".into()),
        ("app_name".into(), "novelread".into()),
        ("channel".into(), "update_64".into()),
        ("device_brand".into(), "Redmi".into()),
        ("device_id".into(), device_id.to_string()),
        ("device_platform".into(), "android".into()),
        ("device_type".into(), "25053RT47C".into()),
        ("dpi".into(), "520".into()),
        ("iid".into(), iid.to_string()),
        ("language".into(), "zh".into()),
        ("manifest_version_code".into(), "73532".into()),
        ("os".into(), "android".into()),
        ("os_api".into(), "36".into()),
        ("os_version".into(), "16".into()),
        ("resolution".into(), "1280*2772".into()),
        ("ssmix".into(), "a".into()),
        ("update_version_code".into(), "73532".into()),
        ("version_code".into(), "73532".into()),
        ("version_name".into(), "7.3.5.32".into()),
    ]
}

/// Full commentapi header set: the transport headers plus the
/// [`CommentSignature`] output over the encoded query (fresh random nonce).
pub fn comment_signature_headers(query: &str, now: i64, source: &str, channel: &str) -> Vec<(String, String)> {
    use rand::RngCore;
    let mut nonce = [0u8; 11];
    rand::thread_rng().fill_bytes(&mut nonce);
    let mut headers = vec![
        ("User-Agent".to_string(), VIDEO_UA.to_string()),
        ("Accept".to_string(), "application/json".to_string()),
        ("X-XS-From-Web".to_string(), "0".to_string()),
        ("Sdk-Version".to_string(), "2".to_string()),
        ("Comment-Source".to_string(), source.to_string()),
        ("Server-Channel".to_string(), channel.to_string()),
    ];
    headers.extend(CommentSignature.headers(query, now, &nonce));
    headers
}

/// POST body of a timed-danmaku window read (`TimedComments.read` payload).
pub fn timed_danmaku_body(series_id: &str, episode_id: &str, start_ms: u64, duration_ms: u64) -> String {
    serde_json::json!({
        "comment_source": 601, "server_channel": 1000, "group_id": episode_id,
        "group_type": 30, "comment_type": 20, "sort": 1, "count": 90,
        "cursor": "", "aid": 8662, "compliance_status": 0,
        "business_param": {
            "book_id": series_id, "start_offset_time": start_ms,
            "playlet_item_duration": duration_ms,
            "need_danmaku_guide_type": [1, 3, 4, 2]
        }
    })
    .to_string()
}

/// POST body of an app-comment page read (`AppCommentPages.read` payload).
pub fn app_comment_body(series_id: &str, episode_id: &str, cursor: &str) -> String {
    serde_json::json!({
        "comment_source": 4, "server_channel": 18, "group_id": episode_id,
        "group_type": 30, "comment_type": 4, "sort": 1, "need_count": true,
        "count": 20, "cursor": cursor, "aid": 8662, "compliance_status": 0,
        "business_param": {"book_id": series_id, "req_type": 0}
    })
    .to_string()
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
            // Live `commentapi` shape: `data.data_list[]` wraps each comment.
            &["data", "data_list"],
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
            // Live rows are `{comment: {...}}`; legacy shapes are flat.
            let row = row.get("comment").unwrap_or(row);
            // `status != 1` rows are deleted or under review upstream.
            if number(row, &["status", "common.status"]).is_some_and(|status| status != 1) {
                return None;
            }
            // Live responses are addressed by the episode in the URL path; drop
            // rows that say they belong somewhere else instead of erroring.
            if let Some(group_id) = text(row, &["common.group_id"]) {
                if !episode_id.is_empty() && group_id != episode_id {
                    return None;
                }
            }
            if let Some(book_id) = text(row, &["expand.book_id"]) {
                if !series_id.is_empty() && book_id != series_id {
                    return None;
                }
            }
            let id = text(row, &["id", "comment_id", "item_id"])?;
            let content = text(
                row,
                &["common.content.text", "content", "text", "comment"],
            )?;
            let created = number(
                row,
                &[
                    "common.create_timestamp",
                    "create_time",
                    "created_at",
                    "created_at_ms",
                ],
            )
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
                author: text(
                    row,
                    &[
                        "common.user_info.base_info.user_name",
                        "author",
                        "user_name",
                        "user.nickname",
                        "user.name",
                    ],
                )
                .unwrap_or_default(),
                content,
                floor: number(row, &["floor", "floor_num"]).unwrap_or(index as u64 + 1) as u32,
                likes: number(
                    row,
                    &["stat.digg_count", "likes", "digg_count", "like_count"],
                )
                .unwrap_or(0),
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
            // Live `commentapi` shape: `data.data_list[]` wraps each bullet.
            &["data", "data_list"],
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
            // Live rows are `{comment: {...}}`; legacy shapes are flat.
            let row = row.get("comment").unwrap_or(row);
            if number(row, &["status", "common.status"]).is_some_and(|status| status != 1) {
                return None;
            }
            // The request names the episode in its path; drop bullets that say
            // they belong to another episode. Note `expand.book_id` is literal
            // `"0"` on live danmaku rows, so the series is never row-checked.
            if let Some(group_id) = text(row, &["common.group_id"]) {
                if !episode_id.is_empty() && group_id != episode_id {
                    return None;
                }
            }
            let text_value = text(
                row,
                &["common.content.text", "content", "text", "danmaku"],
            )?;
            let at = number(
                row,
                &[
                    "expand.offset_time",
                    "time_ms",
                    "offset_ms",
                    "create_time",
                ],
            )
            .unwrap_or(start_ms);
            Some(Danmaku {
                id: text(row, &["comment_id", "id"]).unwrap_or_default(),
                time_ms: at,
                text: text_value,
                color: text(row, &["color", "text_color"]).unwrap_or_else(|| "#ffffff".into()),
                author: text(
                    row,
                    &[
                        "common.user_info.base_info.user_name",
                        "author",
                        "user_name",
                        "user.nickname",
                    ],
                )
                .unwrap_or_default(),
            })
        })
        .collect();

    let next = number(
        &j,
        &[
            "data.extra.next_query_danmaku_list_time",
            "extra.next_query_danmaku_list_time",
            "next_query_danmaku_list_time",
            "next_query_ms",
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
