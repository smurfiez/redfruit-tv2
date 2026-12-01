// SPDX-License-Identifier: GPL-3.0-only
//! Catalog, discover, search, rankings, detail, related works & producer credits.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

pub mod detail;
pub mod home;
pub mod producers;
pub mod ranking;
pub mod related;
pub mod search;
pub mod suggest;

pub use detail::detail_merge;
pub use detail::EpisodeRef;
pub use detail::ProducerInfo;
pub use detail::SeriesDetail;
pub use home::{CatalogPage, CategoryTab, SeriesCard, TopicChip};
pub use home::home_feed;
pub use ranking::{ranking_feed, RankBoard};
pub use related::{related_works, order_by_season, RelatedWork};
pub use producers::{producer_works, ProducerWorks, verified};
pub use search::search_feed;
pub use suggest::suggest;
pub use home::CatalogPage as CatalogPageDto;
