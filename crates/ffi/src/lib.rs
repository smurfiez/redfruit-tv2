// SPDX-License-Identifier: GPL-3.0-only
//! Flutter <-> Rust bridge crate (FRB 2.13).
//!
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

mod local;
mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. */

pub mod api;
pub mod dto;
pub mod engine;
pub mod real_engine;

pub use api::ping;
pub use engine::{engine, set_engine_for_testing, BoxFuture, EngineApi, UnavailableEngine};
