//! Redfruit TV core protocol engine.
//!
//! Single source of truth for all upstream protocols, cryptography, device
//! identity, playback resolution and the in-process localhost server.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

#![recursion_limit = "256"]

pub mod crypto;
pub mod error;
pub mod http;
pub mod identity;
pub mod local_srv;
pub mod playback;
pub mod scope;