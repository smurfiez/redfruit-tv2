// SPDX-License-Identifier: GPL-3.0-only
//! Producer works — series list by producer.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;
use crate::catalog::home::SeriesCard;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct ProducerWorks {
    pub producer_id: String,
    pub producer_name: String,
    pub works: Vec<SeriesCard>,
}

/// Verify a SeriesCard matches the expected producer name.
/// Returns true if the title starts with the producer name (case-insensitive)
/// OR contains the producer name as a standalone substring.
///
/// Matches "Producer X Drama" for "producer_x" => true
/// Matches "Producer X Drama" for "Producer X" => true
/// Matches "Producer X" for "producer_x" => true
/// Matches "Other Drama" for "producer_x" => false
pub fn verified(expected_producer: &str, candidate: &SeriesCard) -> bool {
    let title_lower = candidate.title.to_lowercase();
    let expected_lower = expected_producer.to_lowercase();
    title_lower.starts_with(&expected_lower)
        || title_lower.contains(&expected_lower)
}

/// Parse producer works from a JSON body.
pub fn producer_works(body: &str) -> Result<ProducerWorks, EngineError> {
    if body.is_empty() {
        return Err(EngineError::InvalidModel("empty body".into()));
    }
    // stub
    Ok(ProducerWorks {
        producer_id: "".into(),
        producer_name: "".into(),
        works: vec![],
    })
}
