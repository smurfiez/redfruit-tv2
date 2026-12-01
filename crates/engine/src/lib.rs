// SPDX-License-Identifier: GPL-3.0-only
//! Redfruit TV2 engine — Rust crypto, networking, catalog, social.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

pub mod catalog;
pub mod crypto;
pub mod error;
pub mod http;
pub mod identity;
pub mod playback;
pub mod scope;
pub mod social;

pub use catalog::detail::detail_merge;
pub use catalog::home::{CatalogPage, CategoryTab, SeriesCard, TopicChip, home_feed};
pub use catalog::search::search_feed;
pub use catalog::suggest::suggest;
pub use catalog::ranking::{ranking_feed, RankBoard};
pub use catalog::related::{related_works, order_by_season, RelatedWork};
pub use catalog::producers::{producer_works, ProducerWorks};
pub use catalog::detail::{EpisodeRef, ProducerInfo, SeriesDetail};
pub use catalog::home::CatalogPage as CatalogPageDto;

pub mod local_srv;
pub use local_srv::image_proxy::fetch_image;
pub use local_srv::stream_proxy::decrypt_window;
pub use local_srv::phone_input::{router as phone_router, SSDP_DESCRIPTION};
