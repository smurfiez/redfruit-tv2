// SPDX-License-Identifier: GPL-3.0-only
//! Producer works — the Detail screen's producer rail and its paginated search.
//! Ported from hongguoTV commit 101dc55 (`Producers.kt:13-34`). GPL-3.0-only.

use crate::catalog::clean_url;
use crate::catalog::home::SeriesCard;
use crate::catalog::search::{is_series_id, search_page, SearchKind};
use crate::error::EngineError;
use serde_json::Value;
use std::collections::HashMap;

/// A production studio. `id` is the upstream `media_id`, which is NOT a social
/// profile user id (`Producers.kt`), and stays blank when upstream omits it.
#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Producer {
    pub id: String,
    pub name: String,
}

/// One `book_id` credited to a producer.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct ProducerCredit {
    pub producer: Producer,
    pub series: SeriesCard,
}

/// Credit index keyed by `book_id` (`Producers.parse`).
#[derive(Clone, Debug, Default)]
pub struct Credits {
    entries: HashMap<String, ProducerCredit>,
}

impl Credits {
    pub fn get(&self, series_id: &str) -> Option<&ProducerCredit> {
        self.entries.get(series_id)
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn insert(&mut self, credit: ProducerCredit) {
        self.entries.insert(credit.series.id.clone(), credit);
    }
}

/// One page of a producer's works.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct ProducerWorks {
    pub producer_id: String,
    pub producer_name: String,
    pub works: Vec<SeriesCard>,
    pub page: i32,
    pub has_more: bool,
}

impl ProducerWorks {
    /// The page to request for more works by the same producer, if any.
    pub fn next_page(&self) -> Option<i32> {
        if self.has_more {
            Some(self.page + 1)
        } else {
            None
        }
    }
}

/// `Producers.parse`: build the `book_id -> credit` index from the producer
/// profile body. Rows without a numeric `book_id` or with a blank `author` are
/// dropped, and a non-zero `code` is an upstream rejection.
pub fn parse_credits(body: &str) -> Result<Credits, EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let root: Value = serde_json::from_str(body).map_err(|_| {
        EngineError::InvalidModel("producer profile response is not recognisable JSON".into())
    })?;
    let code = int_of(&root, &["code", "Code"]).unwrap_or(-1);
    if code != 0 {
        return Err(EngineError::UpstreamRejected { code: code as i32 });
    }
    let rows = root
        .get("data")
        .and_then(Value::as_array)
        .ok_or_else(|| EngineError::InvalidModel("producer profile data format changed".into()))?;

    let mut credits = Credits::default();
    for row in rows {
        let id = text_of(row, "book_id").unwrap_or_default();
        let name = text_of(row, "author").unwrap_or_default();
        if !is_series_id(&id) || name.is_empty() {
            continue;
        }
        let media = text_of(row, "media_id").unwrap_or_default();
        let producer = Producer {
            id: if is_media_id(&media) {
                media
            } else {
                String::new()
            },
            name,
        };
        let count = int_of(
            row,
            &[
                "total_chapter_num",
                "chapter_number",
                "final_chapter_number",
            ],
        )
        .unwrap_or(0)
        .max(0);
        let series = SeriesCard {
            id,
            title: text_of(row, "book_name").unwrap_or_default(),
            cover_url: clean_url(&text_of(row, "thumb_url").unwrap_or_default()),
            badge: if count > 0 {
                format!("全 {count} 集")
            } else {
                String::new()
            },
            tags: Vec::new(),
            episode_count: count as u32,
            score: String::new(),
            first_episode_id: String::new(),
            synopsis: text_of(row, "abstract"),
            upcoming: false,
        };
        credits.insert(ProducerCredit { producer, series });
    }
    Ok(credits)
}

/// `Producers.matches`: the id wins when the expected producer has one, otherwise
/// the display name has to be identical.
pub fn matches(expected: &Producer, actual: &Producer) -> bool {
    if !expected.id.is_empty() {
        actual.id == expected.id
    } else {
        actual.name == expected.name
    }
}

/// `Producers.verified`: keep candidate search hits that the credit index
/// confirms belong to the expected producer. This is what drops false-positive
/// search results (same actor/theme, unrelated studio).
pub fn verified(
    expected_producer: &Producer,
    candidates: &[SeriesCard],
    credits: &Credits,
) -> Vec<SeriesCard> {
    let mut out: Vec<SeriesCard> = Vec::new();
    for candidate in candidates {
        if out.iter().any(|kept| kept.id == candidate.id) {
            continue;
        }
        if credits
            .get(&candidate.id)
            .map(|credit| matches(expected_producer, &credit.producer))
            .unwrap_or(false)
        {
            out.push(candidate.clone());
        }
    }
    out
}

/// Works by `expected` on one page of the producer search.
///
/// The producer rail searches the producer's name and then verifies every hit
/// against `credits`, because upstream search happily returns unrelated series
/// that merely mention the studio. `search_body` is a `SearchPayload` page.
pub fn producer_works(
    search_body: &str,
    expected: &Producer,
    credits: &Credits,
    kind: SearchKind,
    page: i32,
) -> Result<ProducerWorks, EngineError> {
    let page = page.clamp(1, 100);
    let found = search_page(search_body, kind)?;
    Ok(ProducerWorks {
        producer_id: expected.id.clone(),
        producer_name: expected.name.clone(),
        works: verified(expected, &found.items, credits),
        page,
        has_more: found.has_more,
    })
}

/// Resolve a studio's real profile `user_id` from a name-search response.
///
/// The detail screen's producer `media_id` is *not* a profile user id — its
/// profile resolves to a placeholder `用户…` account with no 剧作 tab. The real
/// account is carried by the search celebrity cell (`show_type` 519):
/// `celebrity_user_list[].base_info.user_name` matches the studio name and
/// `celebrity_user_list[].user_id` (or the `cell_url` `uid=` param) is the
/// profile id to feed the works endpoint.
pub fn parse_celebrity_user_id(search_body: &str, name: &str) -> Option<String> {
    let needle = name.trim();
    if needle.is_empty() {
        return None;
    }
    let root: Value = serde_json::from_str(search_body.trim()).ok()?;
    let tabs = root.get("search_tabs").and_then(Value::as_array)?;
    for tab in tabs {
        let Some(cells) = tab.get("data").and_then(Value::as_array) else {
            continue;
        };
        for cell in cells {
            let Some(list) = cell.get("celebrity_user_list").and_then(Value::as_array) else {
                continue;
            };
            for entry in list {
                let user_name = entry
                    .get("base_info")
                    .and_then(|b| b.get("user_name"))
                    .and_then(Value::as_str)
                    .unwrap_or("");
                if user_name.trim() != needle {
                    continue;
                }
                if let Some(id) = entry.get("user_id").and_then(scalar_text) {
                    if !id.is_empty() {
                        return Some(id);
                    }
                }
                // Belt-and-suspenders: the cell_url encodes the same id.
                if let Some(url) = cell.get("cell_url").and_then(Value::as_str) {
                    if let Some(id) = uid_from(url) {
                        return Some(id);
                    }
                }
            }
        }
    }
    None
}

/// Find the 剧作 (works) tab in a user-works-tabs response.
///
/// Mirrors the SDK `ParseWorksTab`: a sub-tab literally named 剧作 wins,
/// otherwise the tab named 剧作 with its 全部 (or first) sub-tab; when the tab
/// has no sub-tabs the sub id is `0`. Returns `(tab_type, sub_tab_type)`.
pub fn parse_works_tab(body: &str) -> Option<(i64, i64)> {
    let root: Value = serde_json::from_str(body.trim()).ok()?;
    let tabs = root
        .get("data")
        .and_then(|d| d.get("tabs"))
        .and_then(Value::as_array)?;
    const WORKS_TAB: &str = "剧作";
    // 1. A sub-tab literally named 剧作 under any tab.
    for tab in tabs {
        let Some(tab_type) = int_of(tab, &["tab_type"]) else {
            continue;
        };
        let Some(subs) = tab.get("sub_tabs").and_then(Value::as_array) else {
            continue;
        };
        for sub in subs {
            if sub.get("name").and_then(Value::as_str) == Some(WORKS_TAB) {
                let sub_type = int_of(sub, &["sub_tab_type", "tab_type"]).unwrap_or(0);
                return Some((tab_type, sub_type));
            }
        }
    }
    // 2. The tab named 剧作: 全部 sub-tab if present, else first sub, else 0.
    let tab = tabs
        .iter()
        .find(|t| t.get("name").and_then(Value::as_str) == Some(WORKS_TAB))?;
    let tab_type = int_of(tab, &["tab_type"])?;
    let sub_type = tab
        .get("sub_tabs")
        .and_then(Value::as_array)
        .filter(|list| !list.is_empty())
        .and_then(|list| {
            list.iter()
                .find(|s| s.get("name").and_then(Value::as_str) == Some("全部"))
                .or_else(|| list.first())
        })
        .and_then(|s| int_of(s, &["sub_tab_type", "tab_type"]))
        .unwrap_or(0);
    Some((tab_type, sub_type))
}

/// Parse a user-works page (`data.data_list[].video`) into series cards.
///
/// Live shape (tab_type 11): each item wraps the playable card in `.video`:
/// `video_id` is the series id, `common.{title,cover,intro}`,
/// `expand.{episode_cnt,sub_title_list[]}`, `stat.{hot,play_cnt}`.
/// `data.common_list_info.has_more` drives pagination.
pub fn parse_user_works(body: &str) -> Result<(Vec<SeriesCard>, bool), EngineError> {
    if body.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let root: Value = serde_json::from_str(body.trim()).map_err(|_| {
        EngineError::InvalidModel("user works response is not recognisable JSON".into())
    })?;
    let code = int_of(&root, &["code", "Code"]).unwrap_or(-1);
    if code != 0 {
        return Err(EngineError::UpstreamRejected { code: code as i32 });
    }
    let data = root
        .get("data")
        .ok_or_else(|| EngineError::InvalidModel("user works data is missing".into()))?;
    let list = data
        .get("data_list")
        .and_then(Value::as_array)
        .ok_or_else(|| EngineError::InvalidModel("user works has no data_list".into()))?;

    let mut works: Vec<SeriesCard> = Vec::new();
    for item in list {
        let Some(video) = item.get("video").filter(|v| v.is_object()) else {
            continue;
        };
        let id = video
            .get("video_id")
            .and_then(scalar_text)
            .unwrap_or_default();
        let common = video.get("common");
        let title = common
            .and_then(|c| c.get("title").and_then(scalar_text))
            .unwrap_or_default();
        if id.is_empty() || title.is_empty() {
            continue;
        }
        let expand = video.get("expand");
        let count = expand
            .and_then(|e| int_of(e, &["episode_cnt"]))
            .unwrap_or(0)
            .max(0);
        let cover = common
            .and_then(|c| c.get("cover").and_then(scalar_text))
            .unwrap_or_default();
        let intro = common.and_then(|c| c.get("intro").and_then(scalar_text));
        let tags = expand
            .and_then(|e| e.get("sub_title_list").and_then(Value::as_array))
            .map(|rows| {
                rows.iter()
                    .filter_map(|t| t.get("text").and_then(scalar_text))
                    .filter(|t| !t.is_empty())
                    .take(5)
                    .collect()
            })
            .unwrap_or_default();
        works.push(SeriesCard {
            id,
            title,
            cover_url: clean_url(&cover),
            badge: if count > 0 {
                format!("全 {count} 集")
            } else {
                String::new()
            },
            tags,
            episode_count: count as u32,
            score: String::new(),
            first_episode_id: String::new(),
            synopsis: intro,
            upcoming: false,
        });
    }

    let has_more = data
        .get("common_list_info")
        .and_then(|c| c.get("has_more"))
        .map(flag_of)
        .unwrap_or(false);
    Ok((works, has_more))
}

/// Extract studio-verified [`Credits`] from a `search/tab/v1/` payload when
/// the studio's profile `user/works` endpoint exposes no `data_list`.
///
/// Upstream search cells carry the studio name on `video.video_detail.brand`,
/// `video.copyright`, `video.author`, `video.brand`, or
/// `cell.search_high_light.brand.text`. Matching against `expected.name`
/// keeps only series genuinely credited to that studio and drops unrelated
/// hits that merely share a title keyword.
pub fn search_credits_for(search_body: &str, expected: &Producer) -> Credits {
    let needle = expected.name.trim();
    if needle.is_empty() {
        return Credits::default();
    }
    let Ok(root) = serde_json::from_str::<Value>(search_body.trim_start_matches('\u{feff}')) else {
        return Credits::default();
    };
    let Some(tabs) = root
        .get("search_tabs")
        .or_else(|| root.get("data").and_then(|d| d.get("search_tabs")))
        .and_then(Value::as_array)
    else {
        return Credits::default();
    };

    let mut credits = Credits::default();
    for tab in tabs {
        let Some(rows) = tab.get("data").and_then(Value::as_array) else {
            continue;
        };
        for cell in rows {
            let embedded: Option<Value> = match cell.get("lynx_data") {
                Some(Value::Object(object)) => Some(Value::Object(object.clone())),
                Some(Value::String(raw)) => serde_json::from_str::<Value>(raw).ok(),
                _ => None,
            };
            let mut cells: Vec<&Value> = vec![cell];
            if let Some(Value::Object(embedded)) = &embedded {
                if let Some(inner) = embedded.get("cell_data").and_then(Value::as_array) {
                    cells.extend(inner.iter());
                }
            }
            for row in cells {
                let row_brand = row
                    .get("search_high_light")
                    .and_then(|h| h.get("brand"))
                    .and_then(|b| text_of(b, "text"));
                let videos: Vec<&Value> = match row.get("video_data") {
                    Some(Value::Array(list)) => list.iter().collect(),
                    Some(single @ Value::Object(_)) => vec![single],
                    _ => Vec::new(),
                };
                for video in videos {
                    let id = video
                        .get("series_id")
                        .and_then(scalar_text)
                        .or_else(|| row.get("book_id").and_then(scalar_text))
                        .or_else(|| row.get("search_result_id").and_then(scalar_text))
                        .unwrap_or_default();
                    if !is_series_id(&id) {
                        continue;
                    }
                    let detail = video.get("video_detail");
                    let candidates = [
                        text_of(video, "copyright"),
                        text_of(video, "author"),
                        text_of(video, "brand"),
                        detail.and_then(|d| text_of(d, "brand")),
                        detail.and_then(|d| text_of(d, "copyright")),
                        row_brand.clone(),
                    ];
                    if candidates
                        .into_iter()
                        .flatten()
                        .any(|label| label == needle)
                    {
                        let title = text_of(video, "series_title")
                            .or_else(|| text_of(video, "series_name"))
                            .or_else(|| text_of(video, "title"))
                            .unwrap_or_default();
                        credits.insert(ProducerCredit {
                            producer: expected.clone(),
                            series: SeriesCard {
                                id,
                                title,
                                cover_url: String::new(),
                                badge: String::new(),
                                tags: Vec::new(),
                                episode_count: 0,
                                score: String::new(),
                                first_episode_id: String::new(),
                                synopsis: None,
                                upcoming: false,
                            },
                        });
                    }
                }
            }
        }
    }
    credits
}

/// Pull the `uid=` value out of a `sslocal://guest_profile?uid=…` cell url.
fn uid_from(url: &str) -> Option<String> {
    let query = url.split('?').nth(1)?;
    for pair in query.split('&') {
        let mut it = pair.splitn(2, '=');
        if it.next() == Some("uid") {
            let value = it.next()?.trim();
            if !value.is_empty() {
                return Some(value.to_string());
            }
        }
    }
    None
}

/// A string or number rendered as text (ids / counts arrive either way).
fn scalar_text(value: &Value) -> Option<String> {
    match value {
        Value::String(raw) => {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        }
        Value::Number(number) => Some(number.to_string()),
        _ => None,
    }
}

/// `has_more` accepts boolean, number and `"1"/"true"` spellings.
fn flag_of(value: &Value) -> bool {
    match value {
        Value::Bool(flag) => *flag,
        Value::Number(n) => n.as_i64().unwrap_or(0) != 0,
        Value::String(s) => s == "1" || s.eq_ignore_ascii_case("true"),
        _ => false,
    }
}

/// `[1-9][0-9]{0,29}` — a media id is never zero-prefixed.
fn is_media_id(id: &str) -> bool {
    let mut chars = id.chars();
    match chars.next() {
        Some(first) if ('1'..='9').contains(&first) => chars.all(|c| c.is_ascii_digit()),
        _ => false,
    }
}

fn int_of(value: &Value, keys: &[&str]) -> Option<i64> {
    for key in keys {
        match value.get(*key) {
            Some(Value::Number(number)) => {
                if let Some(parsed) = number.as_i64() {
                    return Some(parsed);
                }
                if let Some(parsed) = number.as_f64() {
                    return Some(parsed as i64);
                }
            }
            Some(Value::String(raw)) => {
                if let Ok(parsed) = raw.trim().parse::<i64>() {
                    return Some(parsed);
                }
            }
            _ => {}
        }
    }
    None
}

fn text_of(value: &Value, key: &str) -> Option<String> {
    match value.get(key) {
        Some(Value::String(raw)) => {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const PROFILE: &str = r#"{"code":0,"data":[
        {"book_id":"111","media_id":"9001","author":"星河工作室","book_name":"星河 第一季","total_chapter_num":80,"thumb_url":"https:\\/\\/cdn.test\\/a.jpg","abstract":"简介"},
        {"book_id":"abc","media_id":"9001","author":"星河工作室","book_name":"坏 ID"},
        {"book_id":"333","media_id":"0","author":"别的厂牌","book_name":"别人的剧","chapter_number":12}
    ]}"#;

    #[test]
    fn credits_keep_valid_rows_and_drop_bad_ids() {
        let credits = parse_credits(PROFILE).unwrap();
        assert_eq!(credits.len(), 2);
        let credit = credits.get("111").unwrap();
        assert_eq!(credit.producer.id, "9001");
        assert_eq!(credit.producer.name, "星河工作室");
        assert_eq!(credit.series.badge, "全 80 集");
        assert_eq!(credit.series.cover_url, "https://cdn.test/a.jpg");
        // A media_id of 0 is not a real profile id.
        assert_eq!(credits.get("333").unwrap().producer.id, "");
    }

    #[test]
    fn verification_uses_the_id_then_falls_back_to_the_name() {
        let by_id = Producer {
            id: "9001".into(),
            name: "星河工作室".into(),
        };
        let by_name = Producer {
            id: String::new(),
            name: "别的厂牌".into(),
        };
        assert!(matches(
            &by_id,
            &Producer {
                id: "9001".into(),
                name: "改名了".into()
            }
        ));
        assert!(!matches(
            &by_id,
            &Producer {
                id: "9002".into(),
                name: "星河工作室".into()
            }
        ));
        assert!(matches(
            &by_name,
            &Producer {
                id: "42".into(),
                name: "别的厂牌".into()
            }
        ));
    }

    fn fixture(name: &str) -> String {
        let path = format!("{}/tests/fixtures/{name}", env!("CARGO_MANIFEST_DIR"));
        std::fs::read_to_string(&path).unwrap_or_else(|_| panic!("fixture {name} missing"))
    }

    #[test]
    fn parse_celebrity_user_id_finds_the_studio_account() {
        let body = fixture("producer_search_celebrity.json");
        let id = parse_celebrity_user_id(&body, "星际动漫").expect("celebrity user id");
        assert_eq!(id, "3203354718897424");
        assert!(parse_celebrity_user_id(&body, "不存在的工作室").is_none());
        assert!(parse_celebrity_user_id(&body, "").is_none());
    }

    #[test]
    fn parse_works_tab_picks_the_drama_tab_with_empty_subs() {
        let body = fixture("producer_tabs_live.json");
        let (tab, sub) = parse_works_tab(&body).expect("works tab");
        assert_eq!(tab, 11);
        assert_eq!(sub, 0);
    }

    #[test]
    fn parse_user_works_reads_the_live_data_list_shape() {
        let body = fixture("producer_works_live.json");
        let (works, has_more) = parse_user_works(&body).expect("user works parse");
        assert_eq!(works.len(), 2);
        assert!(!has_more, "two works fit one page");
        assert_eq!(works[0].id, "7693819998103424025");
        assert_eq!(works[0].title, "星渊战纪");
        assert_eq!(works[0].episode_count, 15);
        assert!(works[0].tags.contains(&"科幻".to_string()));
        assert!(!works[0].cover_url.is_empty());
        assert!(works[0].synopsis.is_some());
        assert_eq!(works[1].id, "7693465938972134425");
        assert_eq!(works[1].title, "神豪：从零开始");
    }

    #[test]
    fn search_credits_for_keeps_studio_brand_hits_and_drops_unrelated_ones() {
        let body = fixture("producer_search_celebrity.json");
        let expected = Producer {
            id: "1841775693215755".into(),
            name: "星际动漫".into(),
        };
        let credits = search_credits_for(&body, &expected);
        let page = producer_works(&body, &expected, &credits, SearchKind::Short, 1)
            .expect("producer search fallback parses");
        let ids: Vec<&str> = page.works.iter().map(|c| c.id.as_str()).collect();
        assert_eq!(ids, vec!["7693819998103424025", "7693465938972134425"]);
    }
}
