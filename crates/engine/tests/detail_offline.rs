// SPDX-License-Identifier: GPL-3.0-only
//! Offline detail tests.

#[test]
fn detail_parses_full_series_with_episodes() {
    let json = r#"{"id":"series_123","title":"Test Series","cover_url":"https://example.test/cover.jpg","description":"A test drama series","tags":["热门","奇幻"],"status":"连载中","total_episodes":40,"producer":{"id":"producer_1","name":"Test Studio"},"upcoming":false,"episodes":[{"id":"ep_1","number":1,"title":"第 1 集","duration_ms":1800000},{"id":"ep_2","number":2,"title":"第 2 集","duration_ms":2100000},{"id":"ep_3","number":3,"title":"第 3 集","duration_ms":1950000}]}"#;
    let detail = redfruit_engine::catalog::detail::detail_merge(json).unwrap();
    assert_eq!(detail.id, "series_123");
    assert_eq!(detail.title, "Test Series");
    assert_eq!(detail.cover_url, "https://example.test/cover.jpg");
    assert_eq!(detail.description, "A test drama series");
    assert_eq!(detail.tags, vec!["热门", "奇幻"]);
    assert_eq!(detail.status_label, "连载中");
    assert_eq!(detail.total_episodes, 40);
    assert_eq!(detail.producer, Some(redfruit_engine::catalog::detail::ProducerInfo { id: "producer_1".to_string(), name: "Test Studio".to_string() }));
    assert_eq!(detail.upcoming, false);
    assert_eq!(detail.episodes.len(), 3);
    assert_eq!(detail.episodes[0].id, "ep_1");
    assert_eq!(detail.episodes[0].number, 1);
    assert_eq!(detail.episodes[0].title, "第 1 集");
    assert_eq!(detail.episodes[0].duration_ms, Some(1800000));
    assert_eq!(detail.episodes[2].number, 3);
}

#[test]
fn detail_parses_producer_as_optional_field() {
    let json = r#"{"id":"s1","title":"Test","cover_url":"","description":"","tags":[],"total_episodes":0,"episodes":[]}"#;
    let detail = redfruit_engine::catalog::detail::detail_merge(json).unwrap();
    assert_eq!(detail.producer, None);
    assert_eq!(detail.episodes.len(), 0);
    assert_eq!(detail.total_episodes, 0);
    assert_eq!(detail.status_label, "连载中");
}

#[test]
fn detail_rejects_empty_body() {
    let result = redfruit_engine::catalog::detail::detail_merge("");
    assert!(matches!(result, Err(redfruit_engine::error::EngineError::InvalidModel { .. })));
}
