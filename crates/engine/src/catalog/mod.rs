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
use crate::local_srv::stream_proxy::retryable;
use crate::scope::RequestScope;
use std::time::Duration;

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
/// Same number as [`crate::scope::MAX_BODY_BYTES`], which enforces it while the
/// body streams in; this copy still guards the parsed-body path.
pub const FEED_RESPONSE_LIMIT: usize = crate::scope::MAX_BODY_BYTES;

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
    ///
    /// The whole rotation shares one [`RequestScope::foreground`] deadline (8s),
    /// so retrying can never cost `hosts x retries x 8s`: at most one pass over
    /// the hosts plus a single second chance for the first host, all inside the
    /// same 8s budget (P3-5).
    pub async fn fetch_text_with(
        &self,
        client: &HttpClient,
        path_and_query: &str,
        headers: &[(String, String)],
    ) -> Result<String, EngineError> {
        let scope = RequestScope::foreground();
        let mut last: EngineError = EngineError::EmptyResponse;
        let mut first_failure: Option<EngineError> = None;

        for (index, host) in self.hosts.iter().enumerate() {
            let url = format!("{host}{path_and_query}");
            match Self::attempt(&scope, client, &url, headers).await {
                Ok(body) => return Ok(body),
                Err(problem) if !rotates(&problem) => return Err(problem),
                Err(problem) => {
                    let problem = normalize(problem);
                    if index == 0 {
                        first_failure = Some(problem.clone());
                    }
                    let retry_after = match &problem {
                        EngineError::RateLimited { retry_after_secs } => *retry_after_secs,
                        _ => None,
                    };
                    // Honour `Retry-After` inside the shared budget; a wait
                    // longer than what is left leaves no time for another
                    // attempt, so give up with the rate limit itself.
                    if let Some(secs) = retry_after {
                        let wait = Duration::from_secs(secs);
                        if wait >= scope.remaining()? {
                            return Err(problem);
                        }
                        tokio::time::sleep(wait).await;
                    }
                    last = problem;
                }
            }
        }

        // Second chance for the first host. The rest of the rotation is often
        // dead, so a one-off reset on the only live host would otherwise leave a
        // single attempt; an empty 200 or a timeout there is not worth repeating.
        if matches!(&first_failure, Some(error) if retryable(error)) {
            let url = format!("{}{path_and_query}", self.hosts[0]);
            match Self::attempt(&scope, client, &url, headers).await {
                Ok(body) => return Ok(body),
                Err(problem) if !rotates(&problem) => return Err(problem),
                Err(problem) => last = problem,
            }
        }
        Err(last)
    }

    /// One fetch against one host: a usable body, or the failure to rotate on.
    async fn attempt(
        scope: &RequestScope,
        client: &HttpClient,
        url: &str,
        headers: &[(String, String)],
    ) -> Result<String, EngineError> {
        let fetch = scope.sign_and_fetch_with(client, url, None, headers).await?;
        let body = fetch.text;
        if body.trim().is_empty() {
            return Err(EngineError::EmptyResponse);
        }
        if body.len() > FEED_RESPONSE_LIMIT {
            return Err(EngineError::InvalidModel(
                "catalog response exceeds the feed limit".into(),
            ));
        }
        Ok(body)
    }
}

/// Whether another host is worth trying after `error`.
///
/// Transport failures and 5xx come from the shared media-proxy policy
/// ([`retryable`]); the catalog additionally rotates on no answer at all (an
/// empty 200 would blank the Home rail), an expired scope and a rate limit.
fn rotates(error: &EngineError) -> bool {
    retryable(error)
        || matches!(
            error,
            EngineError::EmptyResponse
                | EngineError::RequestTimeout(_)
                | EngineError::Timeout
                | EngineError::RateLimited { .. }
        )
}

/// A 5xx keeps the historical `TransientNetwork` label, so the error a caller
/// sees after every host fails is exactly what the rotation always returned.
fn normalize(problem: EngineError) -> EngineError {
    match problem {
        EngineError::UpstreamRejected { code } if (500..600).contains(&code) => {
            EngineError::TransientNetwork(format!("upstream HTTP {code}"))
        }
        other => other,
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
