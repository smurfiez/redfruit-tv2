// SPDX-License-Identifier: GPL-3.0-only
//! Autocomplete suggestion terms.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;

/// Parse suggestion terms from an upstream body.
///
/// The upstream autocomplete body shape is not part of the ported source, so
/// this returns an explicit error instead of an empty list: an empty suggestion
/// list is indistinguishable from "upstream has no terms" at the UI layer.
pub fn suggest(_query: &str) -> Result<Vec<String>, EngineError> {
    Err(EngineError::InvalidModel(
        "suggest has no body parser yet".into(),
    ))
}
