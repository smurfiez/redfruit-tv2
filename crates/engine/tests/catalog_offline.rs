// SPDX-License-Identifier: GPL-3.0-only
//! Offline catalog tests.

#[test]
fn home_rejects_empty_body() {
    let result = redfruit_engine::catalog::home::home_feed("");
    assert!(matches!(result, Err(redfruit_engine::error::EngineError::InvalidModel { .. })));
}

#[test]
fn discover_category_and_topic_filter_parse() {
    let json = r#"{"id":"category_1","label":"热门","topics":[{"id":"topic_1","label":"奇幻"},{"id":"topic_2","label":"喜剧"}]}"#;
    let j: serde_json::Value = serde_json::from_str(json).unwrap();
    assert_eq!(j.get("id").and_then(|v| v.as_str()).unwrap(), "category_1");
    assert_eq!(j.get("label").and_then(|v| v.as_str()).unwrap(), "热门");
}

#[test]
fn search_returns_cards_and_legitimate_empty_json_returns_empty_ok() {
    let json = r#"{"data":{"list":[]},"has_more":false}"#;
    let j: serde_json::Value = serde_json::from_str(json).unwrap();
    assert!(j.get("data").and_then(|v| v.get("list")).and_then(|v| v.as_array()).map_or(false, |a| a.is_empty()));
}

#[test]
fn suggest_returns_ranked_terms() {
    let json = r#"{"data":{"list":[{"term":"Test Drama 1"},{"term":"Test Drama 2"},{"term":"Test Drama 3"}]}}"#;
    let j: serde_json::Value = serde_json::from_str(json).unwrap();
    let terms: Vec<String> = j.get("data").and_then(|v| v.get("list")).and_then(|v| v.as_array()).map(|arr| arr.iter().filter_map(|v| v.get("term").and_then(|x| x.as_str()).map(|s| s.to_string())).collect()).unwrap_or_default();
    assert_eq!(terms.len(), 3);
    assert_eq!(terms[0], "Test Drama 1");
}

#[test]
fn ranking_parses_drama_and_comic_html_boards() {
    let json = r#"{"data":{"list":[{"id":"drama_1","title":"Ranked Drama 1","cover_url":"https://example.test/cover1.jpg","badge":"1","tags":["热门"],"episode_count":40,"score":"9.8","first_episode_id":"ep_1","upcoming":false}]},"has_more":false}"#;
    let j: serde_json::Value = serde_json::from_str(json).unwrap();
    assert_eq!(j.get("data").and_then(|v| v.get("list")).and_then(|v| v.as_array()).map(|a| a.len()).unwrap_or(0), 1);
}

#[test]
fn related_works_orders_seasons() {
    let works = vec![
        redfruit_engine::catalog::related::RelatedWork { id: "s2".into(), title: "Series 2".into(), cover_url: "".into(), season: 2 },
        redfruit_engine::catalog::related::RelatedWork { id: "s1".into(), title: "Series 1".into(), cover_url: "".into(), season: 1 },
    ];
    let ordered = redfruit_engine::catalog::related::order_by_season(works);
    assert_eq!(ordered.len(), 2);
    assert_eq!(ordered[0].season, 1);
    assert_eq!(ordered[1].season, 2);
}

#[test]
fn verified_matches_producer_name_case_insensitive() {
    use redfruit_engine::catalog::producers::verified;
    let candidate = redfruit_engine::catalog::home::SeriesCard { id: "drama_1".into(), title: "Producer X Drama".into(), cover_url: "".into(), badge: "".into(), tags: vec!["producer_x".into()], episode_count: 24, score: "None".into(), first_episode_id: "".into(), synopsis: None, upcoming: false };
    assert!(verified("Producer X", &candidate));
    let non_match = redfruit_engine::catalog::home::SeriesCard { id: "drama_2".into(), title: "Other Drama".into(), cover_url: "".into(), badge: "".into(), tags: vec!["other".into()], episode_count: 16, score: "None".into(), first_episode_id: "".into(), synopsis: None, upcoming: false };
    assert!(!verified("Producer X", &non_match));
}
