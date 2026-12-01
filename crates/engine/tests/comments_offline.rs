// SPDX-License-Identifier: GPL-3.0-only
//! Offline comments + timed danmaku tests.

#[test]
fn app_comments_parses_rows_filters_status_and_reports_cursor() {
    let body = r#"{
        "common":{"group_id":"e1"},
        "expand":{"book_id":"s1"},
        "cursor":"c2",
        "has_more":true,
        "comments":[
            {"id":"c1","user":{"nickname":"Fan"},"content":"great show","floor":1,
             "likes":7,"create_time":1700000000,"status":1},
            {"id":"c2","user_name":"Spam","content":"removed","status":0}
        ]
    }"#;
    let page = redfruit_engine::social::comments::app_comments("s1", "e1", body, 1).unwrap();
    assert_eq!(1, page.comments.len(), "status != 1 rows must be dropped");
    let first = &page.comments[0];
    assert_eq!("c1", first.id);
    assert_eq!("Fan", first.author);
    assert_eq!("great show", first.content);
    assert_eq!(1, first.floor);
    assert_eq!(7, first.likes);
    assert_eq!(1_700_000_000_000, first.created_at_ms, "seconds become millis");
    assert_eq!(Some("c2".to_string()), page.next_cursor);
    assert!(page.has_more);
}

#[test]
fn app_comments_rejects_mismatched_series_or_episode() {
    let body = r#"{"common":{"group_id":"wrong_ep"},"expand":{"book_id":"s1"},"comments":[]}"#;
    assert!(redfruit_engine::social::comments::app_comments("s1", "e1", body, 1).is_err());

    let body2 = r#"{"common":{"group_id":"e1"},"expand":{"book_id":"wrong_series"},"comments":[]}"#;
    assert!(redfruit_engine::social::comments::app_comments("s1", "e1", body2, 1).is_err());
}

#[test]
fn app_comments_without_a_comment_array_is_an_error() {
    let body = r#"{"common":{"group_id":"e1"},"expand":{"book_id":"s1"}}"#;
    let error = redfruit_engine::social::comments::app_comments("s1", "e1", body, 1).unwrap_err();
    assert!(
        error.to_string().contains("no comment array"),
        "unexpected: {error}"
    );
}

#[test]
fn timed_danmaku_sets_at_end_when_next_reaches_duration() {
    let body = r##"{
        "common":{"group_id":"e1"},
        "extra":{"next_query_danmaku_list_time":4000},
        "danmaku":[
            {"id":"d1","time_ms":1500,"content":"nice","color":"#ff0000","user_name":"Fan"}
        ]
    }"##;
    let window =
        redfruit_engine::social::comments::timed_danmaku("s1", "e1", 1000, 5000, body, 1).unwrap();
    assert_eq!(1, window.items.len());
    assert_eq!(1500, window.items[0].time_ms);
    assert_eq!("#ff0000", window.items[0].color);
    assert_eq!(4000, window.next_query_ms);
    assert!(!window.at_end);

    let last = r#"{
        "common":{"group_id":"e1"},
        "extra":{"next_query_danmaku_list_time":5000},
        "danmaku":[]
    }"#;
    let window =
        redfruit_engine::social::comments::timed_danmaku("s1", "e1", 4000, 5000, last, 2).unwrap();
    assert!(window.at_end);
    assert_eq!(5000, window.next_query_ms);
}

#[test]
fn timed_danmaku_rejects_start_at_or_past_duration() {
    let body = r#"{"common":{"group_id":"e1"},"danmaku":[]}"#;
    assert!(redfruit_engine::social::comments::timed_danmaku("s1", "e1", 5000, 5000, body, 1).is_err());
    assert!(redfruit_engine::social::comments::timed_danmaku("s1", "e1", 6000, 5000, body, 1).is_err());
}

#[test]
fn public_comments_fallback_extracts_ssr_blocks() {
    let body = r#"<html><body>
        <li class="comment"><span>first take</span></li>
        <li class="comment"><span>second take</span></li>
    </body></html>"#;
    let page =
        redfruit_engine::social::comments::public_comments_fallback("s1", "e1", body).unwrap();
    assert_eq!(2, page.comments.len());
    assert_eq!("first take", page.comments[0].content);
    assert!(!page.has_more);
}
