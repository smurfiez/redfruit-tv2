// SPDX-License-Identifier: GPL-3.0-only
//! Offline catalog tests: home feed, empty-200 rotation, discover, search,
//! suggestions, rankings and the producer rail.
//!
//! Fixtures mirror the upstream shapes ported from hongguoTV commit 101dc55
//! (`RecommendationFeed.kt`, `ContentRepository.kt:412-580`, `ComicRank.kt`,
//! `RankBrowser.kt`, `Producers.kt`). Nothing here touches the network except
//! the loopback `wiremock` servers.

use redfruit_engine::catalog::home::{
    card_from, categories_from, cell_flow_from, discover_page, home_cell_feed, home_feed, CellFlow,
    CELL_CHANGE_PATH, TAB_PATH,
};
use redfruit_engine::catalog::producers::{parse_credits, producer_works, Producer};
use redfruit_engine::catalog::ranking::{
    rank_page, rank_selector_from, ranking_feed, ranking_page, RankBoard,
};
use redfruit_engine::catalog::search::{search_feed_for, search_page, SearchKind};
use redfruit_engine::catalog::suggest::{suggest, suggest_from, MAX_SUGGESTIONS};
use redfruit_engine::catalog::CatalogHosts;
use redfruit_engine::catalog::FEED_RESPONSE_LIMIT;
use redfruit_engine::error::EngineError;
use redfruit_engine::http::build_http_client;
use redfruit_engine::scope::RequestScope;
use std::time::Duration;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// The first-screen mall tab. Cards only exist inside
/// `tab_item[tab_type=="16"].cell_data[].cell_data[].video_data[]`, one row is
/// wrapped in `video_detail`, and the trial episode comes from `video_list`.
const HOME_FIRST_PAGE: &str = r#"{
  "code": 0,
  "data": {
    "tab_item": [
      {
        "tab_type": "17",
        "session_id": "other-tab",
        "cell_data": [
          {"cell_data": [{"video_data": [{"series_id": "999", "series_title": "别的专栏"}]}]}
        ]
      },
      {
        "tab_type": "16",
        "session_id": "sess-abc",
        "bottom_unlimited": true,
        "client_template": 7,
        "bookstore_id": "90001",
        "version_tag": "v-2026-11-27",
        "cell_data": [
          {
            "cell_id_str": "55001",
            "cell_data": [
              {
                "video_data": [
                  {
                    "video_detail": {
                      "series_id": "7001",
                      "series_title": "重返1993",
                      "series_cover": "https:\/\/cdn.test\/7001.jpg",
                      "series_intro": "一觉醒来回到 1993",
                      "episode_cnt": 80,
                      "first_vid": "8801"
                    }
                  },
                  {
                    "series_id": "7002",
                    "series_title": "星河 第一季",
                    "series_cover": "https://cdn.test/7002.jpg",
                    "series_intro": "星河争霸",
                    "episode_cnt": 60,
                    "video_list": [
                      {"vid_index": 0, "vid": "990000"},
                      {"vid_index": 1, "vid": "8802"}
                    ]
                  },
                  {"series_id": "not-a-number", "series_title": "非法 ID"},
                  {"series_id": "7003", "series_title": "   "},
                  {"series_id": "7001", "series_title": "重复行"}
                ]
              },
              {
                "video_data": [
                  {"series_id": "7004", "series_title": "空闲单元", "series_cover": "", "episode_cnt": 0}
                ]
              }
            ]
          }
        ]
      }
    ]
  }
}"#;

/// The paginated cell flow: `cell/change/v1` only answers `data.cell_view`.
const HOME_CELL_PAGE: &str = r#"{
  "code": 0,
  "data": {
    "session_id": "sess-abc",
    "next_offset": 6,
    "cell_view": {
      "cell_id_str": "55002",
      "cell_data": [
        {
          "video_data": [
            {
              "series_id": "7005",
              "series_title": "大结局篇",
              "series_cover": "https://cdn.test/7005.jpg",
              "series_intro": "最终季",
              "episode_cnt": 12,
              "first_vid": "8805"
            }
          ]
        }
      ]
    }
  }
}"#;

/// A `cell_view` that is itself one card instead of a cell.
const HOME_CELL_SINGLE_CARD: &str = r#"{
  "code": 0,
  "data": {
    "session_id": "sess-abc",
    "cell_view": {
      "video_data": [
        {"series_id": "7006", "series_title": "单元卡片", "series_cover": "", "episode_cnt": 3}
      ]
    }
  }
}"#;

#[test]
fn home_rejects_empty_body() {
    assert!(matches!(home_feed(""), Err(EngineError::EmptyResponse)));
    assert!(matches!(
        home_feed("   \n"),
        Err(EngineError::EmptyResponse)
    ));
}

#[test]
fn home_parses_recommendation_and_paginates_cell_flow() {
    let first = home_feed(HOME_FIRST_PAGE).expect("tab feed parses");
    assert_eq!(first.page, 1);
    // `tab_type == "17"` is another column and must not leak into the feed.
    assert_eq!(first.items.len(), 3);
    assert_eq!(
        first
            .items
            .iter()
            .map(|c| c.id.as_str())
            .collect::<Vec<_>>(),
        vec!["7001", "7002", "7004"]
    );
    // The recommendation feed always reports more: live offsets keep returning
    // new cards even with `has_more` false, so the caller converges on dupes.
    assert!(first.has_more);
    assert_eq!(first.next_cursor.as_deref(), Some("sess-abc"));

    let detail = &first.items[0];
    assert_eq!(detail.title, "重返1993");
    assert_eq!(detail.cover_url, "https://cdn.test/7001.jpg");
    assert_eq!(detail.badge, "共 80 集");
    assert_eq!(detail.episode_count, 80);
    assert_eq!(detail.synopsis.as_deref(), Some("一觉醒来回到 1993"));
    // `video_detail` is unwrapped and the carousel preview id is kept.
    assert_eq!(detail.first_episode_id, "8801");
    assert!(!detail.upcoming);

    // `video_list[vid_index == 1]` is the trial episode when `first_vid` is absent.
    let second = &first.items[1];
    assert_eq!(second.title, "星河 第一季");
    assert_eq!(second.first_episode_id, "8802");
    assert_eq!(second.badge, "共 60 集");

    // A zero-episode cell keeps an empty badge instead of inventing a count.
    let idle = &first.items[2];
    assert_eq!(idle.badge, "");
    assert_eq!(idle.episode_count, 0);
    assert_eq!(idle.first_episode_id, "");

    // The continuation endpoint answers `data.cell_view` only.
    let cell = home_cell_feed(HOME_CELL_PAGE, 2).expect("cell-change page parses");
    assert_eq!(cell.page, 2);
    assert_eq!(cell.items.len(), 1);
    assert_eq!(cell.items[0].id, "7005");
    assert_eq!(cell.items[0].badge, "共 12 集");
    assert_eq!(cell.items[0].first_episode_id, "8805");
    assert_eq!(cell.next_cursor.as_deref(), Some("sess-abc"));

    // A single-card view is wrapped as a cell before parsing.
    let single = home_cell_feed(HOME_CELL_SINGLE_CARD, 3).expect("single-card view parses");
    assert_eq!(single.page, 3);
    assert_eq!(single.items.len(), 1);
    assert_eq!(single.items[0].id, "7006");
    // `home_feed` recognises the continuation body too, without a page number.
    assert_eq!(
        home_feed(HOME_CELL_PAGE)
            .expect("continuation parses")
            .items[0]
            .id,
        "7005"
    );

    // The continuation context needs the server's explicit opt-in.
    assert_eq!(
        cell_flow_from(HOME_FIRST_PAGE),
        Some(CellFlow {
            cell_id: "55001".into(),
            plan_id: "90001".into(),
            version_tag: "v-2026-11-27".into(),
        })
    );
    let opted_out =
        HOME_FIRST_PAGE.replace("\"bottom_unlimited\": true", "\"bottom_unlimited\": false");
    assert_eq!(cell_flow_from(&opted_out), None);
    assert_eq!(
        CELL_CHANGE_PATH,
        "/reading/bookapi/bookmall/cell/change/v1/"
    );
    assert_eq!(TAB_PATH, "/reading/bookapi/bookmall/tab/v1/");

    // A body with no card array at all is a changed upstream model, not an empty page.
    let broken = home_feed(r#"{"code":0,"data":{"tab_item":[]}}"#);
    assert!(matches!(broken, Err(EngineError::InvalidModel { .. })));

    // A server-rejected page keeps its numeric code.
    assert!(matches!(
        home_feed(r#"{"code":110,"data":{}}"#),
        Err(EngineError::UpstreamRejected { code: 110 })
    ));

    // `session_id` is the pagination marker: a multi-line value is invalid.
    let bad_session = HOME_FIRST_PAGE.replace("\"sess-abc\"", "\"bad\\nsession\"");
    assert!(matches!(
        home_feed(&bad_session),
        Err(EngineError::InvalidModel(_))
    ));
}

#[tokio::test]
async fn empty_200_never_becomes_empty_catalog() {
    let mut hosts = Vec::new();
    let mut servers = Vec::new();
    for _ in 0..3 {
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .and(path("/reading/bookapi/bookmall/tab/v1/"))
            .respond_with(ResponseTemplate::new(200).set_body_string(""))
            .mount(&server)
            .await;
        hosts.push(server.uri());
        servers.push(server);
    }
    let rotation = CatalogHosts::new(hosts).expect("three hosts");
    let client = build_http_client(2_000).expect("http client");

    let body = rotation
        .fetch_text(&client, "/reading/bookapi/bookmall/tab/v1/")
        .await;
    assert!(
        matches!(body, Err(EngineError::EmptyResponse)),
        "an empty 200 must be EmptyResponse, got {body:?}"
    );

    // Every host has to be tried before the feed gives up.
    for server in &servers {
        let requests = server
            .received_requests()
            .await
            .expect("wiremock records requests");
        assert_eq!(
            requests.len(),
            1,
            "each host is rotated through exactly once"
        );
    }
}

#[tokio::test]
async fn host_rotation_recovers_from_a_transient_failure() {
    let failing = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookmall/tab/v1/"))
        .respond_with(ResponseTemplate::new(503))
        .mount(&failing)
        .await;
    let healthy = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookmall/tab/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(HOME_FIRST_PAGE))
        .mount(&healthy)
        .await;
    let unused = MockServer::start().await;

    let rotation =
        CatalogHosts::new(vec![failing.uri(), healthy.uri(), unused.uri()]).expect("three hosts");
    let client = build_http_client(2_000).expect("http client");

    let body = rotation
        .fetch_text(&client, "/reading/bookapi/bookmall/tab/v1/")
        .await
        .expect("the second host answers");
    let page = home_feed(&body).expect("rotated body parses");
    assert_eq!(page.items.len(), 3);
    assert_eq!(
        unused
            .received_requests()
            .await
            .expect("wiremock records requests")
            .len(),
        0,
        "rotation stops at the first usable host"
    );
}

#[test]
fn discover_category_and_topic_filter_parse() {
    let landpage = r#"{
      "code": 0,
      "data": {
        "categories": [
          {"id": "hot", "label": "热门", "topics": [
            {"id": "fantasy", "label": "奇幻"},
            {"id": "comedy", "label": "喜剧"}
          ]},
          {"id": "new", "name": "新剧", "topic_list": [{"id": "urban", "name": "都市"}]}
        ]
      }
    }"#;
    let tabs = categories_from(landpage).expect("landpage parses");
    assert_eq!(tabs.len(), 2);
    assert_eq!(tabs[0].id, "hot");
    assert_eq!(tabs[0].label, "热门");
    assert_eq!(tabs[0].topics.len(), 2);
    assert_eq!(tabs[0].topics[0].id, "fantasy");
    assert_eq!(tabs[0].topics[1].label, "喜剧");
    // `name` / `topic_list` are the alternate upstream spellings.
    assert_eq!(tabs[1].label, "新剧");
    assert_eq!(tabs[1].topics[0].label, "都市");

    let filtered = r#"{
      "code": 0,
      "data": {
        "list": [
          {"id": "7101", "title": "奇幻剧", "cover_url": "https://cdn.test/7101.jpg", "badge": "全 40 集", "tags": ["奇幻"], "episode_count": 40, "score": "9.0", "first_episode_id": "8901", "upcoming": false}
        ],
        "has_more": true,
        "next_cursor": "topic-cursor"
      }
    }"#;
    let page = discover_page(filtered, 3).expect("topic filtered page parses");
    assert_eq!(page.page, 3);
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].id, "7101");
    assert_eq!(page.items[0].tags, vec!["奇幻"]);
    assert!(page.has_more);
    assert_eq!(page.next_cursor.as_deref(), Some("topic-cursor"));

    assert!(matches!(
        categories_from(""),
        Err(EngineError::EmptyResponse)
    ));
}

/// One upstream search page: a comic tab (must never leak into the drama tab),
/// an array cell, a single-object `video_data` cell and a `lynx_data` cell.
const SEARCH_BODY: &str = r#"{
  "code": 0,
  "search_tabs": [
    {
      "tab_type": 19,
      "data": [{"video_data": [{"series_id": "999", "series_name": "漫剧结果"}]}]
    },
    {
      "tab_type": 11,
      "search_id": "search-1",
      "passback": "passback-1",
      "next_offset": "20",
      "has_more": 1,
      "data": [
        {
          "cell_name": "热播",
          "video_data": [
            {
              "series_id": "2001",
              "series_name": "<em>重返</em>1993 第二季",
              "cover": "https:\/\/cdn.test\/2001.jpg",
              "episode_cnt": 80,
              "sub_title": "穿越 · 逆袭",
              "video_desc": "第二季简介"
            },
            {
              "series_id": "2002",
              "series_name": "别的剧",
              "cover_url": "https://cdn.test/2002.jpg",
              "episode_cnt": 0,
              "rec_text": "热播"
            }
          ]
        },
        {
          "lynx_data": "{\"cell_data\":[{\"video_data\":{\"series_id\":\"2003\",\"title\":\"重返1993\",\"series_cover\":\"https://cdn.test/2003.jpg\",\"episode_cnt\":100}}]}"
        },
        {
          "video_data": {"series_id": "not-a-number", "series_name": "非法 ID"}
        }
      ]
    }
  ]
}"#;

#[test]
fn search_returns_cards_and_legitimate_empty_json_returns_empty_ok() {
    let page = search_feed_for(SEARCH_BODY, SearchKind::Short, "重返1993", 2)
        .expect("drama search tab parses");
    assert_eq!(page.page, 2);
    assert!(page.has_more);
    assert_eq!(page.next_cursor.as_deref(), Some("20"));

    // Prioritised: the requested title first, its other season second.
    // Bug 6: the non-title server hit ("别的剧", 2002) is now KEPT and tier-
    // ranked last (Tier 4, server order) instead of dropped, so genre/actor/
    // trope queries like 霸总 still surface results.
    assert_eq!(
        page.items.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
        vec!["2003", "2001", "2002"]
    );
    let season_two = page
        .items
        .iter()
        .find(|c| c.id == "2001")
        .expect("season 2");
    assert_eq!(season_two.title, "重返1993 第二季");
    assert_eq!(season_two.badge, "全 80 集");
    assert_eq!(season_two.cover_url, "https://cdn.test/2001.jpg");
    assert_eq!(season_two.episode_count, 80);
    assert_eq!(season_two.tags, vec!["穿越", "逆袭"]);
    assert_eq!(season_two.synopsis.as_deref(), Some("第二季简介"));

    let embedded = page
        .items
        .iter()
        .find(|c| c.id == "2003")
        .expect("lynx cell");
    assert_eq!(embedded.badge, "全 100 集");
    assert_eq!(embedded.cover_url, "https://cdn.test/2003.jpg");

    // The comic tab keeps its own id space and is never mixed into the drama tab.
    let comic = search_page(SEARCH_BODY, SearchKind::Comic).expect("comic tab parses");
    assert_eq!(comic.items.len(), 1);
    assert_eq!(comic.items[0].id, "999");

    // A legitimate empty result set is Ok(empty); only a blank body is a failure.
    let empty = search_feed_for(
        r#"{"code":0,"search_tabs":[{"tab_type":11,"data":[]}]}"#,
        SearchKind::Short,
        "重返1993",
        1,
    )
    .expect("empty search tab is a valid page");
    assert!(empty.items.is_empty());
    assert!(!empty.has_more);
    assert_eq!(empty.next_cursor, None);
    assert_eq!(empty.page, 1);

    assert!(matches!(
        search_feed_for("", SearchKind::Short, "重返1993", 1),
        Err(EngineError::EmptyResponse)
    ));
    assert!(matches!(
        search_feed_for("   \n", SearchKind::Short, "重返1993", 1),
        Err(EngineError::EmptyResponse)
    ));
    assert!(matches!(
        search_feed_for(r#"{"code":1005}"#, SearchKind::Short, "x", 1),
        Err(EngineError::UpstreamRejected { code: 1005 })
    ));
}

/// `searchSuggestions`: `suggest_list` rows with `name` / `display_words[0]`.
const SUGGEST_BODY: &str = r#"{
  "suggest_list": [
    {"name": "重返1993", "display_words": ["重返1993"]},
    {"name": "", "display_words": ["重返1993 第二季"]},
    {"name": " 重返1993 "},
    {"name": "   "},
    {"name": "重返1993 大结局"},
    {"name": "重返1993 番外"},
    {"name": "重返1993 花絮"},
    {"name": "重返1993 预告"},
    {"name": "重返1993 第九项"},
    {"name": "重返1993 第十项"},
    {"name": "重返1993 第十一项"}
  ]
}"#;

#[test]
fn suggest_returns_ranked_terms() {
    let terms = suggest_from(SUGGEST_BODY).expect("suggestion body parses");
    // Server order is kept, duplicates and blanks are dropped, and the
    // endpoint's `count=8` cap holds.
    assert_eq!(
        terms,
        vec![
            "重返1993",
            "重返1993 第二季",
            "重返1993 大结局",
            "重返1993 番外",
            "重返1993 花絮",
            "重返1993 预告",
            "重返1993 第九项",
            "重返1993 第十项",
        ]
    );
    assert_eq!(terms.len(), MAX_SUGGESTIONS);

    // The app endpoint answers `suggest_words`; bare strings are terms too.
    let app = r#"{"data":{"suggest_words":["重返1993", {"name":"重返1993 第二季"}]}}"#;
    assert_eq!(
        suggest_from(app).expect("app suggestion body parses"),
        vec!["重返1993", "重返1993 第二季"]
    );

    // A blank query is answered locally: no request is issued at all.
    assert_eq!(suggest("  \n ").expect("blank query"), None);
    let path = suggest("重返1993")
        .expect("query fits")
        .expect("a request is needed");
    assert!(path.contains("count=8"), "capped at eight terms: {path}");
    assert!(path.contains("app_id=8662"), "{path}");
    assert!(
        !path.contains("重返"),
        "the query is percent-encoded: {path}"
    );
    assert!(matches!(
        suggest(&"长".repeat(81)),
        Err(EngineError::InvalidModel(_))
    ));

    assert!(matches!(suggest_from(""), Err(EngineError::EmptyResponse)));
    // A body without a term array is a changed model, not "no suggestions".
    assert!(matches!(
        suggest_from(r#"{"code":0}"#),
        Err(EngineError::InvalidModel(_))
    ));
}

/// Drama boards keep the JSON envelope (`data.kind` + card rows).
const DRAMA_RANK_JSON: &str = r#"{
  "code": 0,
  "has_more": true,
  "data": {
    "kind": "hot-drama",
    "list": [
      {
        "video_data": {
          "series_id": "6001",
          "series_name": "第一名",
          "series_cover": "https:\/\/cdn.test\/6001.jpg",
          "series_intro": "榜首",
          "episode_cnt": 40,
          "episode_right_text": "热播",
          "tags": ["都市", "逆袭"]
        }
      },
      {
        "series_id": "6002",
        "series_title": "第二名",
        "cover": "https://cdn.test/6002.jpg",
        "episode_cnt": 36,
        "tags": [{"name": "古装"}]
      }
    ]
  }
}"#;

/// The real `/rank/hot-comic-drama` page: `_ROUTER_DATA` carries the loader
/// payload and deferred cells arrive as `script[data-fn-name]` chunks.
const COMIC_RANK_HTML: &str = r#"<!doctype html>
<html lang="zh">
<head><title>漫剧榜单</title></head>
<body>
<script id="__ROUTER_DATA__" type="application/json">{"loaderData":{"rank_hot-comic-drama/page":{"rankKey":"comic","pageNum":1,"updatedText":"今日已更新","content":{"isSuccess":true,"rankList":[{"seriesId":"6101","title":"漫剧第一名","cover":"https:\/\/cdn.test\/6101.jpg","description":"第一名的简介","episodeCount":24,"rank":1,"heatText":"1200 万","scoreText":"9.5","favoriteText":"8.2 万","tags":["都市","逆袭","系统"]},{"id":"6102","title":"漫剧第二名","cover":"https://cdn.test/6102.jpg","episodeVids":["e1","e2","e3"],"rank":2,"heatText":"900 万","likeText":"3.1 万"},{"seriesId":"6101","title":"重复行","episodeCount":1},{"seriesId":"bad-id","title":"非法 ID"},{"seriesId":"6103","title":"   "}],"pagination":{"pageNum":1,"totalPages":3}}}}}</script>
<main>
<article aria-labelledby="rank-title-6101"><h2 id="rank-title-6101">漫剧第一名</h2></article>
</main>
</body>
</html>"#;

/// Page two as a deferred cell: the router payload no longer has `content`.
const COMIC_RANK_HTML_PAGE_TWO: &str = r#"<!doctype html>
<html lang="zh">
<body>
<script id="__ROUTER_DATA__" type="application/json">{"loaderData":{"rank_hot-comic-drama/page":{"rankKey":"comic","pageNum":2,"updatedText":"今日已更新"}}}</script>
<script data-fn-name="r" data-fn-args='["rank_hot-comic-drama/page","content",{"isSuccess":true,"rankList":[{"seriesId":"6104","title":"漫剧第四名","cover":"https://cdn.test/6104.jpg","episodeCount":12,"rank":3,"heatText":"700 万"}],"pagination":{"pageNum":2,"totalPages":3}}]'></script>
<script data-fn-name="mergeLoaderData" data-fn-args='["rank_hot-comic-drama/page",[{"key":"content","routerDataFnName":"p","routerDataFnArgs":[{"isSuccess":true,"rankList":[{"seriesId":"6104","title":"漫剧第四名","episodeCount":12,"rank":3}],"pagination":{"pageNum":2,"totalPages":3}}]}]]'></script>
</body>
</html>"#;

#[test]
fn ranking_parses_drama_and_comic_html_boards() {
    // Drama boards come from the app envelope.
    assert_eq!(
        ranking_feed(DRAMA_RANK_JSON).expect("drama board metadata parses"),
        RankBoard::HotDrama
    );
    let page = ranking_page(DRAMA_RANK_JSON, 1).expect("drama board parses");
    assert_eq!(page.items.len(), 2);
    // Rank order is the upstream array order, never re-sorted locally.
    assert_eq!(page.items[0].id, "6001");
    assert_eq!(page.items[1].id, "6002");
    // `episode_right_text` wins over the generated badge.
    assert_eq!(page.items[0].badge, "热播");
    assert_eq!(page.items[0].cover_url, "https://cdn.test/6001.jpg");
    assert_eq!(page.items[0].tags, vec!["都市", "逆袭"]);
    assert_eq!(page.items[1].badge, "全 36 集");
    assert_eq!(page.items[1].tags, vec!["古装"]);
    assert!(page.has_more);

    // The Comic board is the website HTML page.
    assert_eq!(
        ranking_feed(COMIC_RANK_HTML).expect("comic html metadata parses"),
        RankBoard::Comic
    );
    let snapshot = rank_page(COMIC_RANK_HTML, 1, RankBoard::Comic).expect("comic board parses");
    assert_eq!(snapshot.board, RankBoard::Comic);
    assert_eq!(snapshot.total_pages, 3);
    assert_eq!(snapshot.updated_text, "今日已更新");
    assert_eq!(snapshot.page.page, 1);
    assert!(snapshot.page.has_more);
    // Rows without a numeric id or a title are dropped; duplicate ids collapse.
    assert_eq!(
        snapshot
            .page
            .items
            .iter()
            .map(|card| card.id.as_str())
            .collect::<Vec<_>>(),
        vec!["6101", "6102"]
    );
    let first = &snapshot.page.items[0];
    assert_eq!(first.title, "漫剧第一名");
    assert_eq!(first.cover_url, "https://cdn.test/6101.jpg");
    assert_eq!(first.badge, "全 24 集");
    assert_eq!(first.episode_count, 24);
    assert_eq!(first.tags, vec!["都市", "逆袭", "系统"]);
    assert_eq!(first.synopsis.as_deref(), Some("第一名的简介"));
    // `episodeVids` supplies the count when `episodeCount` is absent.
    assert_eq!(snapshot.page.items[1].badge, "全 3 集");
    assert_eq!(snapshot.page.items[1].episode_count, 3);

    let position = snapshot.positions.get("6101").expect("rank position");
    assert_eq!(position.rank, Some(1));
    assert_eq!(position.heat, "1200 万");
    assert_eq!(position.metrics, "9.5 · 8.2 万");
    assert_eq!(
        snapshot
            .positions
            .get("6102")
            .expect("rank position")
            .metrics,
        "3.1 万"
    );

    // The loader payload is page 1, so any other page is a mismatch.
    assert!(matches!(
        rank_page(COMIC_RANK_HTML, 3, RankBoard::Comic),
        Err(EngineError::InvalidModel(_))
    ));
    // A one-page board stops the pager on its own page.
    let single_page = COMIC_RANK_HTML.replace("\"totalPages\":3", "\"totalPages\":1");
    let only = rank_page(&single_page, 1, RankBoard::Comic).expect("single-page board parses");
    assert_eq!(only.total_pages, 1);
    assert!(!only.page.has_more);

    // Deferred cell payloads (`r` and `mergeLoaderData`) carry later pages.
    let second = rank_page(COMIC_RANK_HTML_PAGE_TWO, 2, RankBoard::Comic)
        .expect("deferred comic page parses");
    assert_eq!(second.page.page, 2);
    assert_eq!(second.page.items.len(), 1);
    assert_eq!(second.page.items[0].id, "6104");
    assert_eq!(second.page.items[0].badge, "全 12 集");
    assert_eq!(second.positions.get("6104").expect("rank").rank, Some(3));
    assert!(second.page.has_more);

    // Board lookup accepts route, key and JSON kind spellings.
    assert_eq!(
        RankBoard::from_slug("hot-comic-drama"),
        Some(RankBoard::Comic)
    );
    assert_eq!(RankBoard::from_slug("comic"), Some(RankBoard::Comic));
    assert_eq!(RankBoard::from_slug("hot-drama"), Some(RankBoard::HotDrama));
    assert_eq!(
        RankBoard::from_slug("rank_hot-real-drama/page"),
        Some(RankBoard::Real)
    );
    assert_eq!(RankBoard::from_slug("nope"), None);

    // A loader payload for another page is a pagination mismatch.
    assert!(matches!(
        rank_page(COMIC_RANK_HTML, 2, RankBoard::Comic),
        Err(EngineError::InvalidModel(_))
    ));
    // A page without the router payload is a changed model, not an empty board.
    assert!(matches!(
        rank_page("<html><body>暂无榜单</body></html>", 1, RankBoard::Comic),
        Err(EngineError::InvalidModel(_))
    ));
    assert!(matches!(
        ranking_page("", 1),
        Err(EngineError::EmptyResponse)
    ));
}

#[test]
fn ranking_parses_the_live_bookmall_cell_shape() {
    // Captured from GET /reading/bookapi/bookmall/cell/change/v1/
    // (cell_id 7470092475068071998, signed guest). The live shape nests the
    // cards under `data.cell_view.cell_data[].video_data[]`, not `data.list`.
    let path = format!(
        "{}/tests/fixtures/ranking_cell_change.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let body = std::fs::read_to_string(&path).expect("ranking cell fixture exists");
    let page = ranking_page(&body, 1).expect("cell ranking parses");
    assert!(!page.items.is_empty(), "cell ranking returned no cards");
    assert!(page.has_more, "cell ranking has_more should be true");
    assert_eq!(page.next_cursor.as_deref(), Some("10"));
    // The first card of the captured response.
    let first = &page.items[0];
    assert_eq!(first.id, "7705341153675070489");
    assert_eq!(first.title, "归国千金不好惹");
    assert_eq!(first.episode_count, 89);
}

#[test]
fn ranking_selector_parses_outer_and_inner_boards() {
    // The same captured bookmall cell carries `data.cell_view.cell_selector`
    // with the outer content rows and, under each, the inner boards.
    let path = format!(
        "{}/tests/fixtures/ranking_cell_change.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let body = std::fs::read_to_string(&path).expect("ranking cell fixture exists");
    let selector = rank_selector_from(&body).expect("ranking selector parses");

    // Outer content rows: five, in server order, `all` is selected.
    assert_eq!(selector.outer.len(), 5);
    let outer = |id: &str| {
        selector
            .outer
            .iter()
            .find(|d| d.id == id)
            .unwrap_or_else(|| panic!("missing outer row {id}"))
    };
    assert_eq!(selector.outer_selected_id, "all");
    assert_eq!(outer("all").label, "全部");
    assert!(outer("all").selected);
    assert_eq!(outer("series_album").label, "系列剧");
    assert_eq!(outer("comic_series_rank").label, "漫剧");
    assert_eq!(outer("human").label, "真人剧");
    assert_eq!(outer("ai_playlet").label, "AI剧");
    assert!(!outer("human").selected);

    // Inner boards of the selected outer row (`all`): eight, in server order,
    // `ranklist_hot_sc` is selected.
    assert_eq!(selector.inner.len(), 8);
    assert_eq!(selector.inner[0].id, "ranklist_hot_sc");
    assert_eq!(selector.inner[0].label, "推荐榜");
    assert!(selector.inner[0].selected);
    let inner = |id: &str| {
        selector
            .inner
            .iter()
            .find(|d| d.id == id)
            .unwrap_or_else(|| panic!("missing inner board {id}"))
    };
    assert_eq!(inner("ranklist_hot_play_sc").label, "热播榜");
    assert_eq!(inner("ranklist_prestige").label, "臻果榜");
    assert_eq!(inner("ranklist_new_rank_sc").label, "新剧榜");
    assert_eq!(inner("ranklist_hot_search_sc").label, "热搜榜");
    assert_eq!(inner("ranklist_chase_update").label, "追更榜");
    assert_eq!(inner("ranklist_must_watch").label, "必看榜");
    assert_eq!(inner("ranklist_followed").label, "收藏榜");
    assert!(!inner("ranklist_followed").selected);

    // A body with no selector is an empty switcher, not an error.
    let empty = rank_selector_from(r#"{"code":0,"data":{"cell_view":{}}}"#)
        .expect("missing selector is Ok");
    assert!(empty.outer.is_empty());
    assert!(empty.inner.is_empty());
    assert!(empty.outer_selected_id.is_empty());
}

const PRODUCER_PROFILE: &str = r#"{
  "code": 0,
  "data": [
    {"book_id": "111", "media_id": "9001", "author": "星河工作室", "book_name": "星河 第一季", "total_chapter_num": 80, "thumb_url": "https:\/\/cdn.test\/111.jpg", "abstract": "第一季"},
    {"book_id": "222", "media_id": "9002", "author": "别的厂牌", "book_name": "别的剧", "final_chapter_number": 12},
    {"book_id": "333", "media_id": "9001", "author": "星河工作室", "book_name": "星河 第二季", "chapter_number": 60},
    {"book_id": "not-a-number", "media_id": "9001", "author": "星河工作室", "book_name": "非法行"},
    {"book_id": "444", "media_id": "9001", "author": "  ", "book_name": "没有作者"}
  ]
}"#;

const PRODUCER_SEARCH: &str = r#"{
  "code": 0,
  "search_tabs": [
    {
      "tab_type": 11,
      "has_more": true,
      "next_offset": "20",
      "data": [
        {
          "video_data": [
            {"series_id": "111", "series_name": "星河 第一季", "episode_cnt": 80},
            {"series_id": "222", "series_name": "别的剧 星河工作室出品", "episode_cnt": 12},
            {"series_id": "333", "series_name": "星河 第二季", "episode_cnt": 60},
            {"series_id": "444", "series_name": "星河工作室访谈", "episode_cnt": 5}
          ]
        }
      ]
    }
  ]
}"#;

#[test]
fn producer_works_excludes_unverified_candidates() {
    let credits = parse_credits(PRODUCER_PROFILE).expect("producer profile parses");
    // Rows with a non-numeric book id or a blank author are dropped.
    assert_eq!(credits.len(), 3);

    let expected = Producer {
        id: "9001".into(),
        name: "星河工作室".into(),
    };
    let page = producer_works(PRODUCER_SEARCH, &expected, &credits, SearchKind::Short, 2)
        .expect("producer search parses");

    // 222 belongs to another studio and 444 has no credit row: both are search
    // false positives that the credit index removes.
    assert_eq!(
        page.works.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
        vec!["111", "333"]
    );
    assert_eq!(page.producer_id, "9001");
    assert_eq!(page.producer_name, "星河工作室");
    assert_eq!(page.page, 2);
    assert!(page.has_more);
    assert_eq!(page.next_page(), Some(3));
    assert_eq!(page.works[0].badge, "全 80 集");

    // A producer without a usable media id is verified by name instead.
    let unnamed = Producer {
        id: String::new(),
        name: "别的厂牌".into(),
    };
    let by_name = producer_works(PRODUCER_SEARCH, &unnamed, &credits, SearchKind::Short, 1)
        .expect("producer search parses");
    assert_eq!(
        by_name
            .works
            .iter()
            .map(|c| c.id.as_str())
            .collect::<Vec<_>>(),
        vec!["222"],
        "a title that merely mentions the studio is not a credit"
    );

    // A blank search body stays a transport failure.
    assert!(matches!(
        producer_works("", &expected, &credits, SearchKind::Short, 1),
        Err(EngineError::EmptyResponse)
    ));
    assert!(matches!(
        parse_credits(r#"{"code":7}"#),
        Err(EngineError::UpstreamRejected { code: 7 })
    ));
}

#[test]
fn discover_categories_parse_the_live_category_front_shape() {
    // Captured from signed GET /reading/bookapi/new_category/front/v1/. The
    // live shape nests tabs under `data.category_tab_config.tab_list[]` with
    // numeric `category_tab` ids (stringified) and `tab_name` labels.
    let path = format!(
        "{}/tests/fixtures/discover_categories_live.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let body = std::fs::read_to_string(&path).expect("discover categories fixture exists");
    let tabs = categories_from(&body).expect("category front parses");
    assert_eq!(tabs.len(), 3);
    assert_eq!(
        tabs.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(),
        vec!["8", "1", "0"]
    );
    assert_eq!(
        tabs.iter().map(|t| t.label.as_str()).collect::<Vec<_>>(),
        vec!["全部", "男生", "女生"]
    );
}

#[test]
fn discover_feed_parses_the_live_landpage_shape() {
    // Captured from signed POST /reading/distribution/category/landpage/v1/
    // (ShortFilterBody). The live shape nests cards under `data.video_data[]`
    // and paginates with `data.next_offset` (+ `data.session_id`).
    let path = format!(
        "{}/tests/fixtures/discover_feed_live.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let body = std::fs::read_to_string(&path).expect("discover feed fixture exists");
    let page = discover_page(&body, 1).expect("landpage feed parses");
    assert_eq!(page.items.len(), 15);
    assert!(page.has_more);
    assert_eq!(page.next_cursor.as_deref(), Some("15"));
    // The first card of the captured response.
    let first = &page.items[0];
    assert_eq!(first.id, "7408168010982116376");
    assert_eq!(first.title, "不轨");
    assert_eq!(first.episode_count, 39);
    assert!(!first.cover_url.is_empty());
}

#[test]
fn discover_feed_live_parses_category_schema_tags() {
    // The landpage envelope has no `tags` / `category_list`: genres live only
    // inside `category_schema`, a JSON-encoded array of `{"name": ...}` rows.
    let path = format!(
        "{}/tests/fixtures/discover_feed_live.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let body = std::fs::read_to_string(&path).expect("discover feed fixture exists");
    let page = discover_page(&body, 1).expect("landpage feed parses");
    assert!(!page.items.is_empty());

    let first = &page.items[0];
    assert_eq!(first.title, "不轨");
    assert!(!first.tags.is_empty());
    for expected in ["成长", "都市爱情", "重生"] {
        assert!(
            first.tags.iter().any(|tag| tag == expected),
            "first card tags {:?} miss {expected}",
            first.tags
        );
    }

    for card in &page.items {
        assert!(
            !card.tags.is_empty(),
            "card {} ({}) parsed no genre tags",
            card.id,
            card.title
        );
    }
}

#[test]
fn card_from_parses_category_schema_array_form_with_dedupe_and_cap() {
    // Some envelopes send `category_schema` already decoded as an array. The
    // parser must trim and collapse duplicates and keep at most six tags.
    let card = card_from(&serde_json::json!({
        "series_id": "9001",
        "series_title": "数组形态",
        "category_schema": [
            {"category_id": 1, "name": "成长"},
            {"category_id": 2, "name": " 成长 "},
            {"category_id": 3, "name": "都市"},
            {"category_id": 4, "name": ""},
            {"category_id": 5, "name": "重生"},
            {"category_id": 6, "name": "悬疑"},
            {"category_id": 7, "name": "喜剧"},
            {"category_id": 8, "name": "甜宠"},
            {"category_id": 9, "name": "逆袭"}
        ]
    }));
    assert_eq!(card.id, "9001");
    assert_eq!(
        card.tags,
        vec!["成长", "都市", "重生", "悬疑", "喜剧", "甜宠"],
        "array form parses, the repeated 成长 collapses and 逆袭 is over the cap"
    );

    // A blank or malformed schema stays empty instead of inventing tags.
    let blank = card_from(&serde_json::json!({
        "series_id": "9002",
        "category_schema": "   ",
    }));
    assert!(blank.tags.is_empty());
    let malformed = card_from(&serde_json::json!({
        "series_id": "9003",
        "category_schema": "{\"name\":\"成长\"}",
    }));
    assert!(malformed.tags.is_empty());
}

/// Bug 4: the bookmall ranking cell carries its continuation state in
/// `data.session_id` / `data.next_offset`; a parser must expose the session so
/// page 2+ requests can echo it back.
#[test]
fn rank_session_from_extracts_the_cell_session_id() {
    let path = format!(
        "{}/tests/fixtures/ranking_cell_change.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let body = std::fs::read_to_string(&path).expect("ranking cell fixture exists");
    let session = redfruit_engine::catalog::ranking::rank_session_from(&body)
        .expect("session id is present");
    assert!(!session.is_empty());
    // Timestamp prefix + hex suffix, all uppercase (e.g. 202612040147580814C334A4C3F7C63506).
    assert!(
        (20..=64).contains(&session.len()),
        "unexpected session shape: {session}"
    );
    assert!(session.chars().all(|c| c.is_ascii_alphanumeric()));

    // `cell_view.session_id` is the fallback when `data` carries none.
    let nested = r#"{"code":0,"data":{"cell_view":{"session_id":"sess-nested"}}}"#;
    assert_eq!(
        redfruit_engine::catalog::ranking::rank_session_from(nested).as_deref(),
        Some("sess-nested")
    );

    // No session is `None`, never an empty string or an error.
    assert_eq!(
        redfruit_engine::catalog::ranking::rank_session_from(r#"{"code":0,"data":{}}"#),
        None
    );
    assert_eq!(redfruit_engine::catalog::ranking::rank_session_from("not json"), None);
    // A BOM-prefixed body still parses.
    assert_eq!(
        redfruit_engine::catalog::ranking::rank_session_from("\u{feff}{\"data\":{\"session_id\":\"sess-bom\"}}").as_deref(),
        Some("sess-bom")
    );
}

/// Bug 4: the envelope carries no `page` field, so the requested page must be
/// threaded through instead of hardcoding `1`; `has_more` may be a number or a
/// `"1"` string, not just a boolean.
#[test]
fn ranking_threads_the_requested_page_and_flexibly_parses_has_more() {
    // DRAMA_RANK_JSON has no root `page`, so page 3 stays page 3.
    let page = ranking_page(DRAMA_RANK_JSON, 3).expect("drama board parses");
    assert_eq!(page.page, 3);

    // `has_more` spellings: boolean, integer and "1"/"true" strings all count.
    let spelling = |has_more: &str| {
        ranking_page(
            &format!(
                r#"{{"code":0,"has_more":{has_more},"data":{{"kind":"hot-drama","list":[{{"video_data":{{"series_id":"6001","series_name":"剧"}}}}]}}}}"#
            ),
            1,
        )
        .expect("envelope parses")
        .has_more
    };
    assert!(spelling("true"));
    assert!(spelling("1"));
    assert!(spelling("\"1\""));
    assert!(spelling("\"true\""));
    assert!(!spelling("false"));
    assert!(!spelling("0"));

    // A missing flag is `false`, not a parse failure.
    let absent = ranking_page(
        r#"{"code":0,"data":{"kind":"hot-drama","list":[{"video_data":{"series_id":"6001","series_name":"剧"}}]}}"#,
        1,
    )
    .expect("envelope parses");
    assert!(!absent.has_more);
}

/// Bug 4: the cell envelope `page` threads through `cell_view_page`, and its
/// `has_more` falls back to the cell view flag (`data` first).
#[test]
fn ranking_cell_page_threads_page_and_cell_view_has_more_fallback() {
    // `data.has_more` wins when present.
    let with_data = ranking_page(
        r#"{"code":0,"data":{"cell_view":{"cell_data":[{"video_data":[{"series_id":"6001","series_name":"剧"}]}]},"has_more":1}}"#,
        7,
    )
    .expect("cell page parses");
    assert_eq!(with_data.page, 7);
    assert!(with_data.has_more);
    assert!(with_data.next_cursor.is_none(), "no next_offset, no cursor");

    // The cell view flag is the fallback.
    let view_only = ranking_page(
        r#"{"code":0,"data":{"cell_view":{"cell_data":[{"video_data":[{"series_id":"6001","series_name":"剧"}]}],"has_more":true}}}"#,
        7,
    )
    .expect("cell page parses");
    assert!(view_only.has_more);

    // And `next_offset` still becomes the cursor.
    let cursor = ranking_page(
        r#"{"code":0,"data":{"next_offset":10,"cell_view":{"cell_data":[{"video_data":[{"series_id":"6001","series_name":"剧"}]}],"has_more":"1"}}}"#,
        7,
    )
    .expect("cell page parses");
    assert_eq!(cursor.next_cursor.as_deref(), Some("10"));
    assert!(cursor.has_more, "string \"1\" is truthy");
}

/// Bug 6: search pagination must not hinge on the tab's own `has_more`; the
/// `data` / root envelopes and a `passback` / `next_offset` continuation also
/// prove more pages exist.
#[test]
fn search_has_more_falls_back_across_tab_data_root_and_tokens() {
    // Root `data` envelope (no tab-level flag), with `next_offset` under `data`.
    let data_envelope = search_page(
        r#"{
          "code": 0,
          "has_more": true,
          "data": {
            "search_tabs": [
              {"tab_type": 11, "data": [{"video_data": {"series_id": "1", "series_name": "剧"}}]}
            ],
            "has_more": 1,
            "next_offset": "20",
            "passback": "pb-token",
            "search_id": "search-9"
          }
        }"#,
        SearchKind::Short,
    )
    .expect("data envelope parses");
    assert!(data_envelope.has_more);
    assert_eq!(data_envelope.next_offset, Some(20));
    assert_eq!(data_envelope.passback, "pb-token");
    assert_eq!(data_envelope.search_id, "search-9");
    let catalog = data_envelope.into_catalog_page(1);
    assert_eq!(catalog.next_cursor.as_deref(), Some("20"));

    // No explicit flag: a non-empty `passback` alone means more pages.
    let passback_only = search_page(
        r#"{
          "code": 0,
          "data": {
            "search_tabs": [
              {"tab_type": 11, "passback": "opaque-cursor", "data": []}
            ],
            "passback": "root-token"
          }
        }"#,
        SearchKind::Short,
    )
    .expect("passback page parses");
    assert!(passback_only.has_more, "passback implies has_more");
    // The tab's own token wins over the root's.
    assert_eq!(passback_only.passback, "opaque-cursor");

    // No explicit flag, no tokens: not more.
    let exhausted = search_page(
        r#"{"code":0,"search_tabs":[{"tab_type":11,"data":[]}]}"#,
        SearchKind::Short,
    )
    .expect("exhausted page parses");
    assert!(!exhausted.has_more);

    // Alternative tab spellings `tab_has_more` / `is_more` also count.
    for flag in ["tab_has_more", "is_more"] {
        let alternate = search_page(
            &format!(
                r#"{{"code":0,"search_tabs":[{{"tab_type":11,"{flag}":1,"data":[]}}]}}"#
            ),
            SearchKind::Short,
        )
        .expect("alternate flag parses");
        assert!(alternate.has_more, "`{flag}` implies has_more");
    }

    // A `search_id` under `data` is recovered too (page 2+ continuity).
    let id_under_data = search_page(
        r#"{"code":0,"data":{"search_id":"root-search-id","search_tabs":[{"tab_type":11,"data":[]}]}}"#,
        SearchKind::Short,
    )
    .expect("search id under data parses");
    assert_eq!(id_under_data.search_id, "root-search-id");
}

/// Bug 6: `prioritize` keeps the tier order exact → season → other server hits
/// without discarding anything.
#[test]
fn prioritize_keeps_other_server_hits_after_title_matches() {
    let card = |id: &str, title: &str| {
        use redfruit_engine::catalog::home::SeriesCard;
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
    };
    // A genre query the server deliberately answers with titles it does not
    // contain (e.g. 霸总): everything must survive, matches first.
    let ranked = redfruit_engine::catalog::search::prioritize(
        vec![
            card("1", "甜宠总裁的一天"),
            card("2", "霸总"),
            card("3", "霸总爱上我"),
            card("4", "和我毫无关系的剧"),
        ],
        "霸总",
    );
    assert_eq!(
        ranked.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
        // exact → prefix → contains → season → other (server order kept).
        vec!["2", "3", "1", "4"]
    );

    // An empty query leaves the server order alone.
    let neutral = redfruit_engine::catalog::search::prioritize(
        vec![card("1", "甲"), card("2", "乙")],
        "   ",
    );
    assert_eq!(neutral.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(), vec!["1", "2"]);
}

/// Bug 6 (Subagent D seam): `search_params_with_cursor` appends the continuation
/// tokens page 2+ needs, and blank tokens keep the legacy parameter set.
#[test]
fn search_params_with_cursor_appends_tokens_and_stays_backward_compatible() {
    use redfruit_engine::catalog::vendor;
    let device = redfruit_engine::identity::device::default_device();
    let base = vendor::search_params(&device, 1_000, "霸总", 20, 0, "11");

    let blank = vendor::search_params_with_cursor(&device, 1_000, "霸总", 20, 0, "11", "", "");
    assert_eq!(blank, base, "blank cursor is the legacy parameter set");

    let continued = vendor::search_params_with_cursor(
        &device, 1_000, "霸总", 20, 20, "11", "search-1", "passback-1",
    );
    assert!(continued.iter().any(|(k, v)| k == "search_id" && v == "search-1"));
    assert!(continued.iter().any(|(k, v)| k == "passback" && v == "passback-1"));
    assert!(continued.iter().any(|(k, v)| k == "offset" && v == "20"));
    // Everything else is unchanged.
    assert_eq!(continued.len(), base.len() + 2);
}

/// Bug 3 (Subagent D seam): the discover landpage body accepts an optional
/// gender `category_tab`, and the legacy `short_filter_body` payload is
/// byte-identical to `short_filter_body_for(..., None)`.
#[test]
fn short_filter_body_supports_an_optional_category() {
    use redfruit_engine::catalog::vendor;
    let legacy = vendor::short_filter_body(20, 36, "session-1");
    assert_eq!(
        legacy,
        vendor::short_filter_body_for(20, 36, "session-1", None),
        "None reproduces the legacy payload"
    );
    assert_eq!(
        legacy,
        vendor::short_filter_body_for(20, 36, "session-1", Some("")),
        "an empty category also reproduces the legacy payload"
    );

    let body: serde_json::Value =
        serde_json::from_str(&vendor::short_filter_body_for(20, 36, "session-1", Some("1")))
            .expect("body is JSON");
    // Top-level pagination fields stay intact…
    assert_eq!(body["offset"], 20);
    assert_eq!(body["limit"], 36);
    assert_eq!(body["session_id"], "session-1");
    // …and the category lands in the content request.
    assert_eq!(body["content"]["category_tab"], "1");
    assert_eq!(body["content"]["offset"], 20);
    assert_eq!(body["content"]["limit"], 36);

    let unfiltered: serde_json::Value =
        serde_json::from_str(&legacy).expect("legacy body is JSON");
    assert!(unfiltered["content"].get("category_tab").is_none());
}

/// P3-4: the feed limit is enforced *while* the body streams, so an oversized
/// payload is refused at the cap instead of being buffered whole first — and the
/// refusal is terminal, not another host's problem.
#[tokio::test]
async fn oversized_body_is_rejected_at_the_streaming_cap() {
    let huge = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(
            ResponseTemplate::new(200).set_body_bytes(vec![b'x'; FEED_RESPONSE_LIMIT + 1]),
        )
        .mount(&huge)
        .await;
    let healthy = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_string(HOME_FIRST_PAGE))
        .mount(&healthy)
        .await;

    let rotation = CatalogHosts::new(vec![huge.uri(), healthy.uri()]).expect("two hosts");
    let client = build_http_client(redfruit_engine::http::REQUEST_TIMEOUT_MS).expect("http client");

    let outcome = rotation
        .fetch_text(&client, "/reading/bookapi/bookmall/tab/v1/")
        .await;
    assert!(
        matches!(outcome, Err(EngineError::InvalidModel(_))),
        "a body past the cap must be InvalidModel, got {outcome:?}"
    );
    assert_eq!(
        healthy
            .received_requests()
            .await
            .expect("wiremock records requests")
            .len(),
        0,
        "an oversized body is a terminal answer, never a rotation"
    );
}

/// P3-4: a connection that dies mid-body is the device dropping under the
/// request, not an upstream rejection, so the next host has to be tried. Before
/// the fix this surfaced as a generic `Http` error and bypassed rotation.
#[tokio::test]
async fn a_mid_body_reset_rotates_to_the_next_host() {
    let truncated = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-length", "65536")
                .set_body_raw(r#"{"code":0,"data":{"tab_item":"#.as_bytes().to_vec(), "application/json"),
        )
        .mount(&truncated)
        .await;
    let healthy = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_string(HOME_FIRST_PAGE))
        .mount(&healthy)
        .await;

    let rotation = CatalogHosts::new(vec![truncated.uri(), healthy.uri()]).expect("two hosts");
    let client = build_http_client(redfruit_engine::http::REQUEST_TIMEOUT_MS).expect("http client");

    let body = rotation
        .fetch_text(&client, "/reading/bookapi/bookmall/tab/v1/")
        .await
        .expect("the truncated body rotates onto the healthy host");
    assert_eq!(
        home_feed(&body).expect("rotated body parses").items.len(),
        3
    );
    assert_eq!(
        healthy
            .received_requests()
            .await
            .expect("wiremock records requests")
            .len(),
        1,
        "the mid-body reset must reach the second host"
    );

    // Alone, the same host is a *transient* failure: a generic `Http` error was
    // the bug that bypassed rotation in the first place.
    let alone = CatalogHosts::new(vec![truncated.uri()]).expect("one host");
    let solo = alone
        .fetch_text(&client, "/reading/bookapi/bookmall/tab/v1/")
        .await;
    assert!(
        matches!(
            solo,
            Err(EngineError::TransientNetwork(_)) | Err(EngineError::RequestTimeout(_))
        ),
        "a mid-body reset must be transient, got {solo:?}"
    );
}

/// P3-4 item 4: `Retry-After` reaches the caller instead of always `None`.
#[tokio::test]
async fn retry_after_is_read_from_a_429() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(429).insert_header("retry-after", "7"))
        .mount(&server)
        .await;
    let client = build_http_client(2_000).expect("http client");

    let outcome = RequestScope::foreground()
        .sign_and_fetch(&client, &server.uri(), None)
        .await;
    match outcome {
        Err(EngineError::RateLimited { retry_after_secs }) => assert_eq!(retry_after_secs, Some(7)),
        other => panic!("expected a rate limit carrying Retry-After, got {other:?}"),
    }

    // Without the header the rate limit carries no back-off hint.
    let bare = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(429))
        .mount(&bare)
        .await;
    let outcome = RequestScope::foreground()
        .sign_and_fetch(&client, &bare.uri(), None)
        .await;
    assert!(matches!(
        outcome,
        Err(EngineError::RateLimited {
            retry_after_secs: None
        })
    ));
}

/// P3-5: the rotation waits `Retry-After` out inside its own budget before
/// asking the next host, rather than hammering it immediately.
#[tokio::test]
async fn a_rate_limit_honours_retry_after_before_rotating() {
    let limited = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(429).insert_header("retry-after", "1"))
        .mount(&limited)
        .await;
    let healthy = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_string(HOME_FIRST_PAGE))
        .mount(&healthy)
        .await;

    let rotation = CatalogHosts::new(vec![limited.uri(), healthy.uri()]).expect("two hosts");
    let client = build_http_client(redfruit_engine::http::REQUEST_TIMEOUT_MS).expect("http client");

    let started = std::time::Instant::now();
    let body = rotation
        .fetch_text(&client, "/reading/bookapi/bookmall/tab/v1/")
        .await
        .expect("the second host answers after the back-off");
    assert_eq!(
        home_feed(&body).expect("rotated body parses").items.len(),
        3
    );
    assert!(
        started.elapsed() >= Duration::from_secs(1),
        "Retry-After was ignored: {:?}",
        started.elapsed()
    );
}
