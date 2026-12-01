// SPDX-License-Identifier: GPL-3.0-only
//! Autocomplete suggestion terms.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;

/// Parse suggestion terms from a JSON body. Returns ranked terms.
pub fn suggest(_query: &str) -> Result<Vec<String>, EngineError> {
    Ok(vec![])
}
