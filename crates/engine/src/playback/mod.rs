// SPDX-License-Identifier: GPL-3.0-only
// Video model parsing, codec selection and V5 playback resolution.
// Port of PlaybackModels.kt / MobilePlayback.kt (hongguoTV commit 101dc55).
// GPL-3.0-only.

pub mod endpoint;
pub mod parse;
pub mod resolver;
pub mod select;

pub use parse::{candidates, candidates_for, model, Rendition, StreamInfo};
pub use resolver::{resolve_model, resolve_playback, resolve_playback_at};
pub use select::{is_playable, pick};