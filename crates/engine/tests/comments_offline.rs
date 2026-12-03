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

/// Sanitized snippet of the live `POST /novel/commentapi/comment/list/{ep}/v1/`
/// danmaku response (see 08-LIVE-FIXES-LOG.md Stage 19). Text/id/episode ids are
/// replaced; structure and field units are the live ones.
#[test]
fn timed_danmaku_parses_the_live_commentapi_shape() {
    let body = r#"{
        "BaseResp": {"StatusCode": 0, "StatusMessage": "success"},
        "code": 0,
        "data": {
            "common_list_info": {
                "cursor": "{\"start_offset_time\":0,\"end_offset_time\":30000,\"danmaku_count\":6096,\"session_id\":\"…\"}",
                "has_more": true,
                "total": 85
            },
            "data_list": [
                {"comment": {
                    "comment_id": "7712965101545636632",
                    "common": {
                        "comment_type": 0,
                        "content": {"text": "姜姐来啦[鼓掌][鼓掌][鼓掌]"},
                        "create_timestamp": 1795825481,
                        "group_id": "e1",
                        "service_id": 20,
                        "status": 1,
                        "user_info": {"base_info": {}, "user_id": "1026288522375795"}
                    },
                    "expand": {
                        "book_id": "0",
                        "offset_time": 12345,
                        "reply_show_count": 0
                    },
                    "stat": {"digg_count": 3}
                }},
                {"comment": {
                    "comment_id": "7712965000000000009",
                    "common": {
                        "content": {"text": "foreign row"},
                        "group_id": "999999999999",
                        "status": 1,
                        "user_info": {"base_info": {}}
                    },
                    "expand": {"book_id": "0", "offset_time": 1500}
                }}
            ],
            "extra": {"next_query_danmaku_list_time": 30000}
        }
    }"#;
    let window = redfruit_engine::social::comments::timed_danmaku("s1", "e1", 0, 120000, body, 1)
        .expect("live shape parses");
    // The other-episode row is dropped, not an error; danmaku rows carry no
    // series book_id ("0") and no color.
    assert_eq!(1, window.items.len());
    let bullet = &window.items[0];
    assert_eq!("7712965101545636632", bullet.id);
    assert_eq!("姜姐来啦[鼓掌][鼓掌][鼓掌]", bullet.text);
    assert_eq!(12345, bullet.time_ms, "expand.offset_time is milliseconds");
    assert_eq!("#ffffff", bullet.color);
    assert_eq!(30000, window.next_query_ms);
    assert!(!window.at_end);
}

/// Sanitized snippet of the live app-comment page response: real series
/// `book_id`, seconds `create_timestamp`, `stat.digg_count` likes and the
/// `common_list_info` cursor/has_more continuation.
#[test]
fn app_comments_parses_the_live_commentapi_shape() {
    let body = r#"{
        "code": 0,
        "data": {
            "common_list_info": {
                "cursor": "{\"session_id\":\"…\",\"offset\":20}",
                "has_more": true,
                "total": 16381
            },
            "data_list": [
                {"comment": {
                    "comment_id": "7712999999999999991",
                    "common": {
                        "content": {"text": "妖友们好久不见[爱心]"},
                        "create_timestamp": 1795871571,
                        "group_id": "e1",
                        "status": 1,
                        "user_info": {"base_info": {"user_name": "姜月初"}}
                    },
                    "expand": {"book_id": "s1"},
                    "stat": {"digg_count": 569}
                }}
            ]
        }
    }"#;
    let page = redfruit_engine::social::comments::app_comments("s1", "e1", body, 1).unwrap();
    assert_eq!(1, page.comments.len());
    let first = &page.comments[0];
    assert_eq!("姜月初", first.author);
    assert_eq!("妖友们好久不见[爱心]", first.content);
    assert_eq!(569, first.likes);
    assert_eq!(1_795_871_571_000, first.created_at_ms, "seconds become millis");
    assert!(page.next_cursor.is_some());
    assert!(page.has_more);
}
