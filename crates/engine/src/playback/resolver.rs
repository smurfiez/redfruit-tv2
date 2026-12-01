// SPDX-License-Identifier: GPL-3.0-only
//! Playback resolver stub.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::identity::device::Registered;
use crate::error::EngineError;

/// Resolve episode playback metadata. Stub.
pub async fn resolve_model(_session: &Registered, _episode_id: &str) -> Result<(), EngineError> {
    Ok(())
}

/// Resolve episode playback metadata. Stub.
pub async fn resolve_playback(_session: &Registered, _episode_id: &str, _position_ms: u64) -> Result<(), EngineError> {
    Ok(())
}

/// Resolve episode playback metadata. Stub.
pub async fn resolve_playback_at(_session: &Registered, _base: &str) -> Result<(), EngineError> {
    Ok(())
}
