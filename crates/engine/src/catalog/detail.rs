// SPDX-License-Identifier: GPL-3.0-only
//! Series detail with full episode directory, producer info.
//! Ported from hongguoTV commit 101dc55.

use crate::error::EngineError;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize, PartialEq)]
pub struct EpisodeRef {
    pub id: String,
    pub number: u32,
    pub title: String,
    pub duration_ms: Option<u64>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize, PartialEq)]
pub struct ProducerInfo {
    pub id: String,
    pub name: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct SeriesDetail {
    pub id: String,
    pub title: String,
    pub cover_url: String,
    pub description: String,
    pub tags: Vec<String>,
    pub status_label: String,
    pub total_episodes: u32,
    pub producer: Option<ProducerInfo>,
    pub upcoming: bool,
    pub episodes: Vec<EpisodeRef>,
}

/// Parse a detail JSON body into a `SeriesDetail`. Pure function — no network.
pub fn detail_merge(body: &str) -> Result<SeriesDetail, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;

    let id = j.get("id").and_then(|v| v.as_str()).unwrap_or_default().to_string();
    let title = j.get("title").and_then(|v| v.as_str()).unwrap_or_default().to_string();
    let cover_url = j.get("cover_url").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let description = j.get("description").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let tags: Vec<String> = j.get("tags")
        .and_then(|v| v.as_array())
        .map(|a| a.iter().filter_map(|v| v.as_str().map(String::from)).collect())
        .unwrap_or_default();
    let status_label = j.get("status").and_then(|v| v.as_str()).unwrap_or("连载中").to_string();
    let total_episodes = j.get("total_episodes").and_then(|v| v.as_u64()).unwrap_or(0) as u32;

    let producer = j.get("producer")
        .and_then(|v| v.as_object())
        .and_then(|o| {
            let pid = o.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let pname = o.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if pid.is_empty() { None } else { Some(ProducerInfo { id: pid, name: pname }) }
        });

    let upcoming = j.get("upcoming").and_then(|v| v.as_bool()).unwrap_or(false);

    let episodes: Vec<EpisodeRef> = j.get("episodes")
        .and_then(|v| v.as_array())
        .map(|a| a.iter().filter_map(|v| {
            let obj = v.as_object()?;
            Some(EpisodeRef {
                id: obj.get("id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                number: obj.get("number").and_then(|x| x.as_u64()).unwrap_or(0) as u32,
                title: obj.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                duration_ms: obj.get("duration_ms").and_then(|x| x.as_u64()).map(|n| n),
            })
        }).collect())
        .unwrap_or_default();

    Ok(SeriesDetail {
        id,
        title,
        cover_url,
        description,
        tags,
        status_label,
        total_episodes,
        producer,
        upcoming,
        episodes,
    })
}
