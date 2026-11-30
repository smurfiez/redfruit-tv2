//! Redfruit TV core protocol engine.
//!
//! Single source of truth for all upstream protocols, cryptography, device
//! identity, playback resolution and the in-process localhost server.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

pub mod crypto;
pub mod error;
pub mod http;
pub mod scope;