// SPDX-License-Identifier: GPL-3.0-only
//! Catalog, discover, search, rankings, detail, related works & producer credits.
//! Ported from hongguoTV commit 101dc55
//! (`ContentRepository.kt`, `SearchPayload.kt`, `RelatedWorks.kt`, `Producers.kt`).
//! GPL-3.0-only.

pub mod detail;
pub mod home;
pub mod producers;
pub mod ranking;
pub mod related;
pub mod search;
pub mod suggest;
pub mod vendor;

use crate::error::EngineError;
use crate::http::HttpClient;
use crate::scope::RequestScope;

pub use detail::detail_merge;
pub use detail::EpisodeRef;
pub use detail::ProducerInfo;
pub use detail::SeriesDetail;
pub use home::CatalogPage as CatalogPageDto;
pub use home::{cell_flow_from, home_cell_feed, home_feed};
pub use home::{CatalogPage, CategoryTab, CellFlow, SeriesCard, TopicChip};
pub use producers::{
    matches, parse_celebrity_user_id, parse_credits, parse_user_works, parse_works_tab,
    producer_works, search_credits_for, verified, Credits, Producer, ProducerCredit, ProducerWorks,
};
pub use ranking::{
    rank_page, rank_selector_from, rank_session_from, ranking_feed, RankBoard, RankBoardDescriptor,
    RankPosition, RankSelector, RankSnapshot,
};
pub use related::{next_season, order_by_season, parse_related, related_works, RelatedWork};
pub use search::{search_feed, search_feed_for, search_page, SearchKind, SearchPage};
pub use suggest::{suggest, suggest_from, MAX_SUGGESTIONS};

/// Feed hosts from `RecommendationFeed.kt:392` — rotated on a transient or empty
/// answer so a single bad edge cannot turn into an empty catalog.
pub const FEED_HOSTS: [&str; 3] = [
    "https://api5-normal-sinfonlinea.fqnovel.com",
    "https://api5-normal-hl.fqnovel.com",
    "https://api5-normal-lf.fqnovel.com",
];

/// `RecommendationFeed.kt:386` — the mall tab is far larger than account payloads.
pub const FEED_RESPONSE_LIMIT: usize = 16 * 1024 * 1024;

/// Upstream host rotation for the catalog endpoints.
///
/// Kotlin rotates `FEED_HOSTS[attempt % size]` whenever a fetch raises a
/// transient problem; a 200 whose body is blank is treated exactly like a
/// transport failure (`RecommendationFeed.feedResponse`), because silently
/// returning an empty page would blank the Home rail.
#[derive(Clone, Debug)]
pub struct CatalogHosts {
    hosts: Vec<String>,
}

impl CatalogHosts {
    /// Hosts in rotation order. An empty list is rejected — without a host the
    /// caller could never distinguish "no results" from "nothing was asked".
    pub fn new(hosts: Vec<String>) -> Result<Self, EngineError> {
        if hosts.is_empty() {
            return Err(EngineError::InvalidModel(
                "catalog host list is empty".into(),
            ));
        }
        Ok(Self { hosts })
    }

    /// The production `fqnovel` rotation.
    pub fn feed() -> Self {
        Self {
            hosts: FEED_HOSTS.iter().map(|h| h.to_string()).collect(),
        }
    }

    pub fn hosts(&self) -> &[String] {
        &self.hosts
    }

    /// Fetch `path_and_query` from the first host that answers with a usable body.
    ///
    /// Rotates on transient failures (connect/timeout/5xx/429) and on an HTTP 200
    /// with a blank body; returns the last failure when every host is exhausted so
    /// an empty 200 can never masquerade as an empty catalog.
    pub async fn fetch_text(
        &self,
        client: &HttpClient,
        path_and_query: &str,
    ) -> Result<String, EngineError> {
        self.fetch_text_with(client, path_and_query, &[]).await
    }

    /// [`CatalogHosts::fetch_text`] with the caller's headers attached.
    ///
    /// Catalog requests must carry the vendor `User-Agent`, `Accept-Language`, the
    /// registered cookie and — for the signed endpoints — the signer output; the
    /// upstream answers a bare request with `100103 PARAM_INVALID` or a blank 200.
    pub async fn fetch_text_with(
        &self,
        client: &HttpClient,
        path_and_query: &str,
        headers: &[(String, String)],
    ) -> Result<String, EngineError> {
        let mut last: EngineError = EngineError::EmptyResponse;
        for host in &self.hosts {
            let url = format!("{host}{path_and_query}");
            let attempt = RequestScope::foreground()
                .sign_and_fetch_with(client, &url, None, headers)
                .await;
            match attempt {
                Ok(fetch) => {
                    let body = fetch.text;
                    if body.trim().is_empty() {
                        last = EngineError::EmptyResponse;
                        continue;
                    }
                    if body.len() > FEED_RESPONSE_LIMIT {
                        return Err(EngineError::InvalidModel(
                            "catalog response exceeds the feed limit".into(),
                        ));
                    }
                    return Ok(body);
                }
                Err(problem @ EngineError::EmptyResponse)
                | Err(problem @ EngineError::TransientNetwork(_))
                | Err(problem @ EngineError::RequestTimeout(_))
                | Err(problem @ EngineError::Timeout)
                | Err(problem @ EngineError::RateLimited { .. }) => {
                    last = problem;
                }
                Err(EngineError::UpstreamRejected { code }) if (500..600).contains(&code) => {
                    last = EngineError::TransientNetwork(format!("upstream HTTP {code}"));
                }
                Err(problem) => return Err(problem),
            }
        }
        Err(last)
    }
}

impl Default for CatalogHosts {
    fn default() -> Self {
        Self::feed()
    }
}

/// `ContentRepository.kt:51` — the upstream escapes `/` and `&` inside JSON strings.
pub fn clean_url(s: &str) -> String {
    s.replace("\\/", "/")
        .replace("\\u002F", "/")
        .replace("\\u002f", "/")
        .replace("\\u0026", "&")
        .replace("&amp;", "&")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_url_unescapes_upstream_slashes() {
        assert_eq!(
            clean_url("https:\\/\\/cdn.test\\u002Fa.jpg?x=1\\u0026y=2"),
            "https://cdn.test/a.jpg?x=1&y=2"
        );
    }

    #[test]
    fn catalog_hosts_reject_an_empty_rotation() {
        assert!(matches!(
            CatalogHosts::new(vec![]),
            Err(EngineError::InvalidModel(_))
        ));
        assert_eq!(CatalogHosts::feed().hosts().len(), FEED_HOSTS.len());
    }
}
