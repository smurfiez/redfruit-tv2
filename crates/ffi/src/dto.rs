// SPDX-License-Identifier: GPL-3.0-only
//! Flat DTOs crossing the Rust <-> Dart boundary.
//!
//! Every type is `serde`-serialisable so the FRB seam can hand JSON to Dart and
//! the Dart `Bridge` can decode into typed models without duplicating protocol
//! knowledge.

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct EngineInitDto {
    pub device_id: String,
    pub install_id: String,
    pub cache_dir: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct SeriesCardDto {
    pub id: String,
    pub title: String,
    pub cover_url: String,
    pub badge: String,
    pub tags: Vec<String>,
    pub episode_count: u32,
    pub score: Option<String>,
    pub first_episode_id: Option<String>,
    pub synopsis: Option<String>,
    pub upcoming: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct CatalogPageDto {
    pub items: Vec<SeriesCardDto>,
    pub page: i32,
    pub next_cursor: Option<String>,
    pub has_more: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct DiscoverFilterOptionDto {
    pub id: String,
    pub label: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct DiscoverFilterGroupDto {
    /// Upstream selector row type: "genre", "category_dim_theme",
    /// "category_dim_role", "category_dim_epoch", "sort", "gender",
    /// "online_time", "creation_status".
    pub group_type: String,
    /// Localized display label (e.g. "类型", "主题", "设定", "背景", "推荐", "受众", "时间", "状态").
    pub label: String,
    pub options: Vec<DiscoverFilterOptionDto>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct DiscoverFilterSelectionDto {
    pub group_type: String,
    pub option_id: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct DiscoverFilteredPageDto {
    pub items: Vec<SeriesCardDto>,
    pub groups: Vec<DiscoverFilterGroupDto>,
    pub page: i32,
    pub next_cursor: Option<String>,
    pub has_more: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct TopicChipDto {
    pub id: String,
    pub label: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct CategoryTabDto {
    pub id: String,
    pub label: String,
    pub topics: Vec<TopicChipDto>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct RankBoardDto {
    pub id: String,
    pub label: String,
    pub selected: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct RankSelectorDto {
    pub outer_selected_id: String,
    pub outer: Vec<RankBoardDto>,
    pub inner: Vec<RankBoardDto>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct EpisodeRefDto {
    pub id: String,
    pub number: u32,
    pub title: String,
    pub duration_ms: Option<u64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct ProducerInfoDto {
    pub id: String,
    pub name: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct SeriesDetailDto {
    pub id: String,
    pub title: String,
    pub cover_url: String,
    pub description: String,
    pub tags: Vec<String>,
    pub status_label: String,
    pub total_episodes: u32,
    pub producer: Option<ProducerInfoDto>,
    pub upcoming: bool,
    pub episodes: Vec<EpisodeRefDto>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct RelatedWorkDto {
    pub series: SeriesCardDto,
    pub season_number: Option<u32>,
    pub upcoming: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct StreamRenditionDto {
    pub url: String,
    pub quality: String,
    pub key: String,
    pub backup_url: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct StreamLadderDto {
    pub renditions: Vec<StreamRenditionDto>,
    pub selected_index: usize,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct ActiveStreamDto {
    pub token: String,
    pub local_url: String,
    pub quality: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct PhoneInputSessionDto {
    pub token: String,
    pub url: String,
}

/// One query the phone submitted, tagged with the sequence its results carry.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct PhoneInputQueryDto {
    pub seq: u32,
    pub query: String,
}

/// One series the user tapped on the phone page.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct PhoneInputPickDto {
    pub series_id: String,
    pub title: String,
    pub first_episode_id: String,
}

/// One poll answer: a typed query, a tapped pick, or both.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct PhoneInputPollDto {
    pub query: Option<PhoneInputQueryDto>,
    pub pick: Option<PhoneInputPickDto>,
}

/// One search result the TV answers back to the phone page.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct PhoneResultItemDto {
    pub series_id: String,
    pub title: String,
    pub cover_url: String,
    pub episode_count: u32,
    pub first_episode_id: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct CommentDto {
    pub id: String,
    pub user_name: String,
    pub text: String,
    pub likes: u64,
    pub created_at_ms: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct CommentPageDto {
    pub comments: Vec<CommentDto>,
    pub next_cursor: Option<String>,
    pub at_end: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct DanmakuDto {
    pub id: String,
    pub text: String,
    pub at_ms: u64,
    pub color: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct DanmakuWindowDto {
    pub items: Vec<DanmakuDto>,
    pub next_cursor: Option<String>,
    pub at_end: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct QrSessionDto {
    pub session_token: String,
    pub qr_url: String,
    pub app_auth_url: String,
    pub expires_at_ms: i64,
}

/// QR poll status. Credentials are never exposed through `Display`.
#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct QrStatusDto {
    pub state: String,
    /// Present only when `state == "authorized"`; redacted in `Debug`.
    pub credentials_json: Option<String>,
}

impl std::fmt::Debug for QrStatusDto {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("QrStatusDto")
            .field("state", &self.state)
            .field(
                "credentials_json",
                &self.credentials_json.as_ref().map(|_| "[redacted]"),
            )
            .finish()
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct AccountProfileDto {
    pub user_id: String,
    pub name: String,
    pub avatar_url: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct CloudProgressDto {
    pub series_id: String,
    pub episode_id: String,
    pub vid_index: u32,
    pub current_play_ms: u64,
    pub total_ms: u64,
    pub progress_rate: f64,
    pub read_timestamp_ms: i64,
    /// Drama title the cloud list carries (blank upstream rows are enriched
    /// best-effort on the Rust side).
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub cover_url: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct DiagnosticsDto {
    pub device_id: String,
    pub app_version: String,
    /// Video / temporary cache bytes (cleared by `clear_image_cache`).
    pub cache_bytes: u64,
    /// Persistent cover-image cache bytes (cleared only by `clear_cover_cache`).
    pub cover_cache_bytes: u64,
    pub active_streams: u32,
    /// Recent preload/start lifecycle events (oldest first), for on-device
    /// debugging of the disk preloader.
    pub preload_events: Vec<String>,
}

impl QrStatusDto {
    pub fn pending() -> Self {
        Self {
            state: "pending".into(),
            credentials_json: None,
        }
    }
}
