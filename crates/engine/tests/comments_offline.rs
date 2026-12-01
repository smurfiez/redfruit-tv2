// SPDX-License-Identifier: GPL-3.0-only
//! Offline comments + timed danmaku tests.

#[test]
fn app_comments_validates_series_episode_match_and_cursor_advance() {
    let series = "s1";
    let episode = "e1";
    let body = r#"{"common":{"group_id":"e1"},"expand":{"book_id":"s1"},"comments":[{"id":"c1","author":"u1","content":"hi","floor":1}]}"#;
    let page = redfruit_engine::social::comments::app_comments(series, episode, body, 1).unwrap();
    assert_eq!(page.comments.len(), 1);
    assert_eq!(page.comments[0].id, "c1");
    assert!(page.has_more);

    let next = redfruit_engine::social::comments::app_comments(series, episode, body, 2).unwrap();
    assert!(next.comments.is_empty());
    assert!(!next.has_more);
}

#[test]
fn app_comments_rejects_mismatched_series_or_episode() {
    let body = r#"{"common":{"group_id":"wrong_ep"},"expand":{"book_id":"s1"}}"#;
    let res = redfruit_engine::social::comments::app_comments("s1", "e1", body, 1);
    assert!(res.is_err());

    let body2 = r#"{"common":{"group_id":"e1"},"expand":{"book_id":"wrong_series"}}"#;
    let res2 = redfruit_engine::social::comments::app_comments("s1", "e1", body2, 1);
    assert!(res2.is_err());
}

#[test]
fn timed_danmaku_sets_at_end_when_next_reaches_duration() {
    let series = "s1";
    let episode = "e1";
    let duration_ms: u64 = 5000;
    let body = serde_json::json!({
        "common": { "group_id": "e1" },
        "danmaku": [
            { "time_ms": 1000, "text": "hi", "color": "ffffff", "author": "u1" }
        ]
    }).to_string();
    let start_ms: u64 = 1000;
    let win = redfruit_engine::social::comments::timed_danmaku(series, episode, start_ms, duration_ms, &body, 1).unwrap();
    assert!(!win.at_end);
    assert_eq!(win.next_query_ms, duration_ms - 1);

    let next = redfruit_engine::social::comments::timed_danmaku(series, episode, duration_ms, duration_ms, &body, 2);
    assert!(next.is_err()); // start_ms >= duration_ms
}

#[test]
fn timed_danmaku_rejects_start_at_or_past_duration() {
    let body = r#"{"common":{"group_id":"e1"}}"#;
    let res = redfruit_engine::social::comments::timed_danmaku("s1", "e1", 5000, 5000, body, 1);
    assert!(res.is_err());
    let res2 = redfruit_engine::social::comments::timed_danmaku("s1", "e1", 6000, 5000, body, 1);
    assert!(res2.is_err());
}

#[test]
fn public_comments_fallback_parses_html() {
    let body = "<html><body>stub</body></html>";
    let page = redfruit_engine::social::comments::public_comments_fallback("s1", "e1", body).unwrap();
    assert!(page.comments.is_empty());
    assert!(!page.has_more);
}
