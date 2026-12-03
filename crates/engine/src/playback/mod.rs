// SPDX-License-Identifier: GPL-3.0-only
// Video model parsing, codec selection and V5 playback resolution.
// Port of PlaybackModels.kt / MobilePlayback.kt / PlayRetry.kt and
// ContentRepository.kt:982-1069 (hongguoTV commit 101dc55). GPL-3.0-only.

pub mod endpoint;
pub mod parse;
pub mod resolver;
pub mod select;

pub use endpoint::Endpoints;
pub use parse::{
    candidates, candidates_for, model, renditions, Rendition, StreamInfo, StreamLadder,
};
pub use resolver::{
    resolve, PlaybackResolver, ROUTE_ALT_HOST, ROUTE_PLAYER, ROUTE_PRELOAD, ROUTE_V5_ALT_SINGLE,
    ROUTE_V5_SINGLE, ROUTE_VIDEO_TAB,
};
pub use select::{ceiling, is_playable, marked_label, pick, select, DeviceCodecProfile};
