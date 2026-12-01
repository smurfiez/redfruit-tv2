// SPDX-License-Identifier: GPL-3.0-only
//! Offline detail tests: the full episode directory merge, producer extraction
//! and the related-works / next-season resolution used by Cross-Season Auto-Play.
//!
//! Ported shapes come from hongguoTV commit 101dc55 (`EpisodeDirectory.kt:12-40`,
//! `ContentRepository.kt:828-864`, `Producers.kt:13-28`, `RelatedWorks.kt:25-80`).

use redfruit_engine::catalog::detail::{detail_merge, ProducerInfo};
use redfruit_engine::catalog::home::SeriesCard;
use redfruit_engine::catalog::related::{
    next_season, order_by_season, parse_related, related_works, title_season_number, title_stem,
    RelatedWork,
};
use redfruit_engine::error::EngineError;

/// A merged detail: the website payload only exposes preview episode ids
/// (`vid_list`), so the App directory (`data.item_data_list[].item_id`) is the
/// authoritative ordered list. `series_episode_info.episode_cnt` is the only
/// declared count, and the producer comes from the credit row.
const MERGED_DETAIL: &str = r#"{
  "code": 0,
  "series_id": "112233",
  "series_title": "重返1993 第二季",
  "series_cover": "https:\/\/cdn.test\/112233.jpg",
  "series_intro": "第二季全 5 集",
  "tags": ["穿越", "逆袭"],
  "status": "已完结",
  "series_episode_info": {"episode_cnt": 5},
  "vid_list": ["preview-a", "preview-b", "preview-c"],
  "data": {
    "item_data_list": [
      {"item_id": "771001", "item_title": "第 1 集"},
      {"item_id": "771002", "item_title": "第 2 集"},
      {"item_id": "771003", "item_title": "第 3 集"},
      {"item_id": "771004", "item_title": "第 4 集"},
      {"item_id": "771005", "item_title": "第 5 集"}
    ]
  },
  "producer": {"id": "9001", "name": "星河工作室"},
  "upcoming": false,
  "episodes": [
    {"id": "770001", "number": 1, "title": "预览 1", "duration_ms": 1800000},
    {"id": "770002", "number": 2, "title": "预览 2", "duration_ms": 1810000},
    {"id": "770003", "number": 3, "title": "预览 3", "duration_ms": 1820000}
  ]
}"#;

#[test]
fn detail_parses_full_series_with_episodes() {
    let json = r#"{"id":"series_123","title":"Test Series","cover_url":"https://example.test/cover.jpg","description":"A test drama series","tags":["热门","奇幻"],"status":"连载中","total_episodes":40,"producer":{"id":"producer_1","name":"Test Studio"},"upcoming":false,"episodes":[{"id":"ep_1","number":1,"title":"第 1 集","duration_ms":1800000},{"id":"ep_2","number":2,"title":"第 2 集","duration_ms":2100000},{"id":"ep_3","number":3,"title":"第 3 集","duration_ms":1950000}]}"#;
    let detail = detail_merge(json).unwrap();
    assert_eq!(detail.id, "series_123");
    assert_eq!(detail.title, "Test Series");
    assert_eq!(detail.cover_url, "https://example.test/cover.jpg");
    assert_eq!(detail.description, "A test drama series");
    assert_eq!(detail.tags, vec!["热门", "奇幻"]);
    assert_eq!(detail.status_label, "连载中");
    assert_eq!(detail.total_episodes, 40);
    assert_eq!(
        detail.producer,
        Some(ProducerInfo {
            id: "producer_1".to_string(),
            name: "Test Studio".to_string()
        })
    );
    assert!(!detail.upcoming);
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
    let detail = detail_merge(json).unwrap();
    assert_eq!(detail.producer, None);
    assert_eq!(detail.episodes.len(), 0);
    assert_eq!(detail.total_episodes, 0);
    assert_eq!(detail.status_label, "连载中");
}

#[test]
fn detail_rejects_empty_body() {
    assert!(matches!(detail_merge(""), Err(EngineError::EmptyResponse)));
    assert!(matches!(
        detail_merge("   \n"),
        Err(EngineError::EmptyResponse)
    ));
    assert!(matches!(
        detail_merge(r#"{"code":1005}"#),
        Err(EngineError::UpstreamRejected { code: 1005 })
    ));
}

#[test]
fn detail_merges_full_episode_directory_and_extracts_producer() {
    let detail = detail_merge(MERGED_DETAIL).expect("merged detail parses");

    assert_eq!(detail.id, "112233");
    assert_eq!(detail.title, "重返1993 第二季");
    assert_eq!(detail.cover_url, "https://cdn.test/112233.jpg");
    assert_eq!(detail.status_label, "已完结");
    assert_eq!(detail.tags, vec!["穿越", "逆袭"]);
    assert_eq!(
        detail.producer,
        Some(ProducerInfo {
            id: "9001".into(),
            name: "星河工作室".into(),
        }),
        "the producer rail needs the studio id, not the title"
    );

    // `series_episode_info.episode_cnt` is the declared count, so
    // `total_episodes` no longer stays 0 for a web payload.
    assert_eq!(detail.total_episodes, 5);
    // The App directory replaces the preview ids: every episode is present, in
    // upstream order, with the numeric ids the player resolves.
    assert_eq!(detail.episodes.len(), 5);
    assert_eq!(
        detail
            .episodes
            .iter()
            .map(|episode| episode.id.as_str())
            .collect::<Vec<_>>(),
        vec!["771001", "771002", "771003", "771004", "771005"]
    );
    assert_eq!(
        detail
            .episodes
            .iter()
            .map(|episode| episode.number)
            .collect::<Vec<_>>(),
        vec![1, 2, 3, 4, 5]
    );
    assert!(
        !detail.episodes.iter().any(|episode| episode.id.starts_with("preview")
            || episode.id.starts_with("770")),
        "preview ids are gone once the full directory arrives"
    );
    assert_eq!(detail.episodes[4].title, "第 5 集");
    assert_eq!(detail.episodes[4].duration_ms, None);

    // A web `vid_list` that is complete, numeric and distinct is used directly.
    let web_only = r#"{
      "series_id": "112234",
      "series_title": "完整网页分集",
      "episode_cnt": 2,
      "vid_list": ["770101", "770102"],
      "episodes": []
    }"#;
    let web = detail_merge(web_only).expect("web directory parses");
    assert_eq!(web.total_episodes, 2);
    assert_eq!(
        web.episodes
            .iter()
            .map(|episode| episode.id.as_str())
            .collect::<Vec<_>>(),
        vec!["770101", "770102"]
    );

    // An upcoming series keeps its directory but flips the flag the Detail screen reads.
    let upcoming = MERGED_DETAIL.replace(r#""upcoming": false"#, r#""upcoming": true"#);
    assert!(detail_merge(&upcoming).expect("upcoming parses").upcoming);

    assert!(matches!(
        detail_merge("not json"),
        Err(EngineError::InvalidModel { .. }))
    );
}

#[test]
fn detail_derives_total_episodes_and_producer_from_the_credit_rows() {
    // A web payload that only carries `episode_cnt` still reports the count.
    let count_only = r#"{"series_id":"112235","series_title":"只有集数","episode_cnt":12}"#;
    let detail = detail_merge(count_only).expect("count-only detail parses");
    assert_eq!(detail.total_episodes, 12);
    assert!(detail.episodes.is_empty());
    assert_eq!(detail.producer, None);

    // `multi-detail` rows are the credit source (`Producers.parse`): book_id
    // selects the row, media_id is the studio and author its name.
    let multi = r#"{
      "code": 0,
      "series_id": "112233",
      "data": [
        {"book_id": "112233", "media_id": "9001", "author": "星河工作室", "book_name": "重返1993 第二季"},
        {"book_id": "445566", "media_id": "9002", "author": "别的厂牌", "book_name": "别的剧"}
      ]
    }"#;
    let credits = detail_merge(multi).expect("multi-detail parses");
    assert_eq!(
        credits.producer,
        Some(ProducerInfo {
            id: "9001".into(),
            name: "星河工作室".into(),
        })
    );
    // A blank media id is not a usable producer id, but the name still stands.
    let by_name = r#"{"code":0,"series_id":"998877","data":[{"book_id":"998877","media_id":"","author":"独立厂牌"}]}"#;
    assert_eq!(
        detail_merge(by_name).expect("media-less credit parses").producer,
        Some(ProducerInfo {
            id: String::new(),
            name: "独立厂牌".into(),
        })
    );

    // A directory shorter than the declared count is rejected, not trimmed: the
    // preview ids stay visible instead of a truncated list.
    let short = r#"{
      "series_id": "112236",
      "series_title": "目录不完整",
      "episode_cnt": 4,
      "data": {"item_data_list": [{"item_id": "771201"}, {"item_id": "771202"}]},
      "episodes": [{"id": "771201", "number": 1, "title": "第 1 集"}]
    }"#;
    let short = detail_merge(short).expect("short directory parses");
    assert_eq!(short.total_episodes, 4);
    assert_eq!(short.episodes.len(), 1);
}

/// `RelatedWorks.kt` shape: a `show_type == 547` cell plus a `相关作品` named cell,
/// one row of each actionable content type and several rows that must be dropped.
const RELATED_BODY: &str = r#"{
  "code": 0,
  "data": [
    {
      "show_type": 547,
      "cell_name": "为你推荐",
      "video_data": [
        {"series_id": "111", "title": "重返1993 第二季", "content_type": 1007, "season_index": 2, "tag_info": {"text": "第二季"}, "cover": "https:\/\/cdn.test\/111.jpg", "episode_cnt": 0},
        {"series_id": "112", "title": "重返1993 第三季", "content_type": 1004, "season_index": 3, "cover": "https:\/\/cdn.test\/112.jpg", "episode_cnt": 80, "video_desc": "第三季简介"},
        {"series_id": "113", "title": "别的剧 第二季", "content_type": 1004, "season_index": 2, "cover": "https://cdn.test/113.jpg", "episode_cnt": 20},
        {"series_id": "114", "title": "同名小说", "content_type": 1001, "episode_cnt": 10},
        {"series_id": "115", "title": "已下架", "content_type": 1004, "episode_cnt": 0, "disable_play": true},
        {"series_id": "111", "title": "重返1993 第二季", "content_type": 1004, "season_index": 2, "episode_cnt": 80}
      ]
    },
    {
      "cell_name": "相关作品",
      "video_data": [
        {"series_id": "116", "title": "重返1993 第四季", "content_type": 1004, "season_index": 4, "episode_cnt": 40}
      ]
    },
    {
      "show_type": 3,
      "cell_name": "编辑推荐",
      "video_data": [
        {"series_id": "117", "title": "无关推荐", "content_type": 1004, "episode_cnt": 10}
      ]
    }
  ]
}"#;

fn series(id: &str, title: &str) -> SeriesCard {
    SeriesCard {
        id: id.into(),
        title: title.into(),
        cover_url: String::new(),
        badge: String::new(),
        tags: vec![],
        episode_count: 0,
        score: String::new(),
        first_episode_id: String::new(),
        synopsis: None,
        upcoming: false,
    }
}

fn ids(works: &[RelatedWork]) -> Vec<String> {
    works.iter().map(|work| work.series.id.clone()).collect()
}

#[test]
fn related_works_orders_seasons_and_identifies_next_season() {
    // Parsing the detail of season 3 excludes season 3 itself.
    let rows = parse_related(RELATED_BODY, "112").expect("related works parse");
    assert_eq!(ids(&rows), vec!["111", "113", "116"]);
    let upcoming = rows.iter().find(|row| row.series.id == "111").expect("season 2");
    assert!(upcoming.upcoming);
    assert_eq!(upcoming.series.badge, "待上线");
    assert_eq!(upcoming.season_number, Some(2));
    let playable = rows.iter().find(|row| row.series.id == "116").expect("season 4");
    assert_eq!(playable.series.badge, "全 40 集");
    assert_eq!(playable.series.cover_url, "", "missing cover stays empty");
    assert_eq!(playable.season_number, Some(4));

    // Season markers are stripped from the franchise stem.
    assert_eq!(title_stem("重返1993·第二季"), "重返1993");
    assert_eq!(title_stem("重返 1993 第三季完结篇"), "重返1993");
    assert_eq!(title_season_number("重返1993 第三季完结篇"), Some(3));

    // Chronological order, independent of the upstream row order; same-season rows
    // tie-break on the title stem so the order is deterministic.
    let mut shuffled = rows.clone();
    shuffled.reverse();
    let ordered = order_by_season(shuffled);
    assert_eq!(ids(&ordered), vec!["113", "111", "116"]);
    assert_eq!(
        ordered
            .iter()
            .map(|work| work.season_number.unwrap_or(0))
            .collect::<Vec<_>>(),
        vec![2, 2, 4]
    );

    // Cross-season auto-play needs the surrounding seasons, including the current one.
    let all = parse_related(RELATED_BODY, "").expect("related works parse");
    let season_two = series("111", "重返1993 第二季");
    let next = next_season(&season_two, &all).expect("season 3 is the next season");
    assert_eq!(next.series.id, "112");
    assert_eq!(next.season_number, Some(3));
    assert!(!next.upcoming);

    // Season 1's next season exists but is still upcoming, so auto-play must not jump.
    let season_one = series("110", "重返1993 第一季");
    assert!(
        next_season(&season_one, &all).is_none(),
        "an upcoming season is not playable"
    );

    // A different franchise never chains, even with the same season numbering.
    assert!(next_season(&series("120", "重返1994 第一季"), &all).is_none());

    // Empty result stays Ok(empty); a transport/format failure is an Err.
    let empty = related_works(r#"{"code":0,"data":[]}"#).expect("empty related list is Ok");
    assert!(empty.is_empty());
    assert!(matches!(
        related_works(""),
        Err(EngineError::EmptyResponse)
    ));
    assert!(matches!(
        related_works(r#"{"code":5001}"#),
        Err(EngineError::UpstreamRejected { code: 5001 })
    ));
    assert!(matches!(
        related_works(r#"{"data":[]}"#),
        Err(EngineError::UpstreamRejected { code: -1 })
    ));
}
