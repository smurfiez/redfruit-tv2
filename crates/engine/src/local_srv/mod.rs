// SPDX-License-Identifier: GPL-3.0-only
// In-process localhost server: CENC stream proxy, rustls image proxy, LAN phone input.
// Port of RemoteVideo.kt / PhoneSearchServer.kt (hongguoTV commit 101dc55). GPL-3.0-only.

pub mod image_proxy;
pub mod phone_input;
pub mod stream_proxy;

pub use image_proxy::{fetch_image, ImageCache, Image};
pub use phone_input::{
    router as phone_router, start_phone_input, validate_lan_ipv4, PhoneInputSession,
    SSDP_DESCRIPTION,
};
pub use stream_proxy::{router as stream_router, StreamSlots, StreamState};
