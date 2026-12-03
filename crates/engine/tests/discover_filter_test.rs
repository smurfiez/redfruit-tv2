// SPDX-License-Identifier: GPL-3.0-only
//! Offline tests for the selector-filtered discover protocol: request bodies,
//! the captured selector-panel response and cursor/dedupe behaviour.
//!
//! No live upstream calls: request shapes are inspected as JSON and responses
//! come from a checked-in fixture or inline bodies.

use redfruit_engine::catalog::home::{
    discover_page, filtered_discover_page, DISCOVER_FILTER_LABELS,
};
use redfruit_engine::catalog::vendor::discover_filter_body;
use redfruit_engine::error::EngineError;
use serde_json::Value;

fn fixture(name: &str) -> String {
    let path = format!("{}/tests/fixtures/{name}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read_to_string(&path).expect("fixture exists")
}

fn select(key: &str, value: &str) -> (String, String) {
    (key.to_string(), value.to_string())
}

#[test]
fn first_page_body_asks_for_the_selector_panel() {
    let body = discover_filter_body(&[], 0, 18, "");
    let j: Value = serde_json::from_str(&body).expect("request body is JSON");
    assert_eq!(j["offset"], 0);
    assert_eq!(j["limit"], 18);
    assert_eq!(j["need_selector_panel"], true);
    assert_eq!(j["req_type"], "default");
    assert_eq!(j["client_req_type"], 3);
    assert_eq!(j["filter_ids"], "");
    assert_eq!(j["session_id"], "");
    assert_eq!(j["req_scene"], "default");

    let select_items = j["select_items"].as_object().expect("select_items object");
    assert_eq!(select_items.len(), DISCOVER_FILTER_LABELS.len());
    for (key, _) in DISCOVER_FILTER_LABELS {
        assert_eq!(
            select_items.get(key),
            Some(&serde_json::json!([])),
            "dimension {key} must be sent as an empty array"
        );
    }
}

#[test]
fn comic_and_ai_genres_switch_the_request_scene() {
    for scene in ["comic_series", "ai_series"] {
        let selections = [select("genre", scene)];
        let j: Value = serde_json::from_str(&discover_filter_body(&selections, 0, 18, "")).unwrap();
        assert_eq!(j["req_scene"], scene);
        assert_eq!(j["select_items"]["genre"], serde_json::json!([scene]));
        assert_eq!(j["select_items"]["category_dim_theme"], serde_json::json!([]));
    }
}

#[test]
fn continuation_body_is_content_only_and_carries_the_cursor() {
    let selections = [
        select("category_dim_theme", "theme_1"),
        select("online_time", "week"),
    ];
    let j: Value =
        serde_json::from_str(&discover_filter_body(&selections, 30, 18, "sess-1")).unwrap();
    assert_eq!(j["need_selector_panel"], false);
    assert_eq!(j["req_type"], "only_content");
    assert_eq!(j["offset"], 30);
    assert_eq!(j["session_id"], "sess-1");
    assert_eq!(j["req_scene"], "default");
    assert_eq!(j["select_items"]["category_dim_theme"], serde_json::json!(["theme_1"]));
    assert_eq!(j["select_items"]["online_time"], serde_json::json!(["week"]));
    assert_eq!(j["select_items"]["genre"], serde_json::json!([]));
}

#[test]
fn request_body_drops_unknown_dimensions_and_malformed_values() {
    let too_long = "a".repeat(81);
    let selections = [
        select("unknown_dimension", "whatever"),
        select("genre", "bad id!"),
        select("sort", &too_long),
        select("sort", ""),
        select("gender", "male_1"),
    ];
    let j: Value = serde_json::from_str(&discover_filter_body(&selections, 0, 18, "")).unwrap();
    assert_eq!(j["req_scene"], "default");
    assert_eq!(j["select_items"].as_object().unwrap().len(), 8);
    assert_eq!(j["select_items"]["gender"], serde_json::json!(["male_1"]));
    assert_eq!(
        j["select_items"].get("unknown_dimension"),
        None,
        "an invalid key must not be added to select_items"
    );
    for key in ["genre", "sort"] {
        assert_eq!(
            j["select_items"].get(key),
            Some(&serde_json::json!([])),
            "malformed values must leave {key} unselected"
        );
    }
}

#[test]
fn filtered_fixture_parses_selector_rows_cards_and_cursor() {
    let body = fixture("discover_filtered_live.json");
    let page = filtered_discover_page(&body, 1, 0, "").expect("filtered fixture parses");

    assert_eq!(page.page, 1);
    assert_eq!(page.items.len(), 2, "duplicated and invalid cards must be dropped");
    assert_eq!(page.items[0].id, "9000000000000000001");
    assert_eq!(page.items[0].title, "漫剧测试");
    assert_eq!(page.items[1].id, "9000000000000000002");
    assert!(page.has_more);
    assert_eq!(
        page.next_cursor.as_deref(),
        Some("30:20261202025833D8AB922DC8B441727290")
    );

    let labels = page
        .groups
        .iter()
        .map(|group| (group.group_type.as_str(), group.label.as_str()))
        .collect::<Vec<_>>();
    assert_eq!(
        labels,
        vec![("genre", "类型"), ("category_dim_theme", "主题"), ("sort", "推荐")]
    );
    let genre = &page.groups[0];
    assert_eq!(
        genre
            .options
            .iter()
            .map(|option| (option.id.as_str(), option.label.as_str()))
            .collect::<Vec<_>>(),
        vec![("comic_series", "漫剧"), ("ai_series", "AI 剧")]
    );
    assert_eq!(page.groups[1].options.len(), 2);
    assert_eq!(page.groups[2].options[0].id, "hot");
}

#[test]
fn continuation_without_selector_rows_keeps_the_session_and_advances_the_offset() {
    let body = r#"{
        "code": 0,
        "data": {
            "has_more": true,
            "items": [{"series_id": "1", "title": "第一集"}, {"series_id": "2", "title": "第二集"}],
            "selector_rows": []
        }
    }"#;
    let page = filtered_discover_page(body, 2, 10, "sess-1").expect("content-only page parses");
    assert!(page.groups.is_empty());
    assert_eq!(page.items.len(), 2);
    assert!(page.has_more);
    assert_eq!(page.next_cursor.as_deref(), Some("12:sess-1"));

    // A missing selector panel is equally fine, and an empty upstream session
    // degrades to a plain offset cursor.
    let body = r#"{
        "code": 0,
        "data": {"has_more": true, "video_data": [{"series_id": "3", "title": "第三集"}]}
    }"#;
    let page = filtered_discover_page(body, 3, 12, "sess-1").expect("content-only page parses");
    assert!(page.groups.is_empty());
    assert_eq!(page.next_cursor.as_deref(), Some("13:sess-1"));

    let body = r#"{"code": 0, "data": {"has_more": true, "list": []}}"#;
    let page = filtered_discover_page(body, 4, 13, "").expect("content-only page parses");
    assert_eq!(page.next_cursor.as_deref(), Some("13"));
}

#[test]
fn filtered_page_stops_at_the_pagination_cap_and_rejects_failure_codes() {
    let body = fixture("discover_filtered_live.json");
    let page = filtered_discover_page(&body, 100, 0, "").expect("page 100 parses");
    assert!(!page.has_more, "pagination stops at page 100");
    assert_eq!(page.next_cursor, None);

    let body = r#"{"code": 10001, "message": "upstream rotated"}"#;
    let err = filtered_discover_page(body, 1, 0, "").expect_err("failure code is rejected");
    assert!(matches!(err, EngineError::UpstreamRejected { code: 10001 }));
}

#[test]
fn discover_page_dedupes_cards_by_id_keeping_the_first_title() {
    let body = r#"{
        "code": 0,
        "data": {"items": [
            {"series_id": "1", "title": "首个", "episode_cnt": 12},
            {"series_id": "1", "title": "重复"},
            {"series_id": "2", "title": "另一部"}
        ]}
    }"#;
    let page = discover_page(body, 1).expect("landpage parses");
    assert_eq!(page.items.len(), 2);
    assert_eq!(page.items[0].title, "首个");
    assert_eq!(page.items[1].id, "2");
}
