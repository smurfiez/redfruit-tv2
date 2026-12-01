// SPDX-License-Identifier: GPL-3.0-only
//! Producer works — the Detail screen's producer rail and its paginated search.
//! Ported from hongguoTV commit 101dc55 (`Producers.kt:13-34`). GPL-3.0-only.

use crate::catalog::home::SeriesCard;
use crate::catalog::search::{is_series_id, search_page, SearchKind};
use crate::catalog::clean_url;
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
        return Err(EngineError::UpstreamRejected {
            code: code as i32,
        });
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
            &["total_chapter_num", "chapter_number", "final_chapter_number"],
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
        assert!(matches(&by_id, &Producer { id: "9001".into(), name: "改名了".into() }));
        assert!(!matches(&by_id, &Producer { id: "9002".into(), name: "星河工作室".into() }));
        assert!(matches(&by_name, &Producer { id: "42".into(), name: "别的厂牌".into() }));
    }
}
