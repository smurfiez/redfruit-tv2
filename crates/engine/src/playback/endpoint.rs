// SPDX-License-Identifier: GPL-3.0-only
// Playback endpoint URL construction (video_tab GET + ladder POST + route plan).
// Port of MobilePlayback.kt and PlayRetry.kt (hongguoTV commit 101dc55); the
// route table mirrors `PlayRetryPlan.hosts`. GPL-3.0-only.

use std::collections::BTreeMap;

/// Legacy (non-current-App) model host, kept for the signed catalog path.
pub const PRIMARY_MODEL_HOST: &str = "api5-normal-sinfonlinea.fqnovel.com";
/// Host the current-App ladder POST goes to (`MobilePlayback.ladder`).
pub const LADDER_HOST: &str = "reading.snssdk.com";
/// Host the `video_tab` fallback and the alternate probes use
/// (`PlayRetryPlan.hosts`).
pub const ALT_MODEL_HOSTS: [&str; 3] = [
    "api5-normal-sinfonlineb.fqnovel.com",
    "api5-normal-hl.fqnovel.com",
    "api5-normal-lf.fqnovel.com",
];
/// Path of the current-App ladder POST (legacy `preload` scene).
pub const LADDER_PATH: &str = "/novel/player/multi_video_model/preload/v1";
/// Path of the V5 player POST (SDK 7.4.3.32 `PlaybackV5` primary).
pub const PLAYER_PATH: &str = "/novel/player/multi_video_model/player/v1";
/// Path of the `video_tab` GET fallback.
pub const VIDEO_TAB_PATH: &str = "/reading/bookapi/video_tab/multi_video_model/v1/";
/// Path of the single-episode VOD model (`ContentRepository.singleVideoModel`).
pub const SINGLE_MODEL_PATH: &str = "/novel/player/video_model/v1";
/// Path of the V5-signed single-episode model POST (7.4.7.32 current-App;
/// note the trailing slash, which the 7.4.7.32 client sends).
pub const V5_SINGLE_MODEL_PATH: &str = "/novel/player/video_model/v1/";

/// Version the 7.4.3.32 client advertises on the V5 player request
/// (`PlaybackVersionCode` / `PlaybackVersionName` in the openhongguo SDK).
pub const PLAYBACK_V5_VERSION_CODE: &str = "74332";
pub const PLAYBACK_V5_VERSION_NAME: &str = "7.4.3.32";

/// Query values for the current-app (v5) protocol (MobilePlayback.query currentApp=true).
pub fn query_current_app(device: &BTreeMap<String, String>) -> Vec<(String, String)> {
    let g = |k: &str| device.get(k).cloned().unwrap_or_default();
    vec![
        ("aid".into(), "8662".into()),
        ("app_name".into(), "novelread".into()),
        ("version_code".into(), "74732".into()),
        ("version_name".into(), "7.4.7.32".into()),
        ("update_version_code".into(), "74732".into()),
        ("manifest_version_code".into(), "74732".into()),
        ("os".into(), "android".into()),
        ("ssmix".into(), "a".into()),
        ("channel".into(), "update_64".into()),
        ("device_platform".into(), "android".into()),
        ("device_type".into(), "25053RT47C".into()),
        ("device_brand".into(), "Redmi".into()),
        ("os_version".into(), "16".into()),
        ("os_api".into(), "36".into()),
        ("ac".into(), "wifi".into()),
        ("language".into(), "zh".into()),
        ("host_abi".into(), "arm64-v8a".into()),
        ("iid".into(), g("iid")),
        ("cdid".into(), g("cdid")),
        ("device_id".into(), g("device_id")),
    ]
}

/// Extra `video_tab` query (`MobilePlayback.videoTabRequest` / `tabVideoModel`).
pub fn video_tab_values(id: &str) -> Vec<(String, String)> {
    vec![
        ("video_id".into(), id.to_string()),
        ("video_id_type".into(), "0".into()),
        ("device_level".into(), "1".into()),
        ("need_all_video_definition".into(), "1".into()),
        ("need_mp4_align".into(), "0".into()),
        ("use_os_player".into(), "0".into()),
        ("video_platform".into(), "1024".into()),
        ("source".into(), "0".into()),
        ("from_video_id".into(), String::new()),
    ]
}

/// V5 player query in the exact order the 7.4.3.32 client sends it
/// (`PlaybackV5Pairs`). `_rticket` is emitted empty so the signer fills its slot
/// in place; order is part of the Medusa signature.
pub fn query_playback_v5(device: &BTreeMap<String, String>) -> Vec<(String, String)> {
    let g = |k: &str| device.get(k).cloned().unwrap_or_default();
    let v = PLAYBACK_V5_VERSION_CODE;
    vec![
        ("device_platform".into(), "android".into()),
        ("os".into(), "android".into()),
        ("ssmix".into(), "a".into()),
        ("_rticket".into(), String::new()),
        ("cdid".into(), g("cdid")),
        ("channel".into(), g("channel")),
        ("aid".into(), "8662".into()),
        ("app_name".into(), "novelread".into()),
        ("version_code".into(), v.into()),
        ("version_name".into(), PLAYBACK_V5_VERSION_NAME.into()),
        ("manifest_version_code".into(), v.into()),
        ("update_version_code".into(), v.into()),
        ("resolution".into(), g("resolution")),
        ("dpi".into(), g("dpi")),
        ("device_type".into(), g("device_type")),
        ("device_brand".into(), g("device_brand")),
        ("language".into(), "zh".into()),
        ("os_api".into(), g("os_api")),
        ("os_version".into(), g("os_version")),
        ("ac".into(), "wifi".into()),
        ("host_abi".into(), "arm64-v8a".into()),
        ("dragon_device_type".into(), g("dragon_device_type")),
        ("pv_player".into(), v.into()),
        ("compliance_status".into(), "0".into()),
        ("need_personal_recommend".into(), "1".into()),
        ("player_so_load".into(), "1".into()),
        ("is_android_pad_screen".into(), g("is_android_pad_screen")),
        ("iid".into(), g("iid")),
        ("device_id".into(), g("device_id")),
    ]
}

/// Cronet User-Agent the 7.4.3.32 client sends with the V5 player request
/// (`protocol.PlaybackUserAgent`).
pub fn playback_v5_ua(device: &BTreeMap<String, String>) -> String {
    let g = |k: &str| {
        device
            .get(k)
            .map(String::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or("")
    };
    let os_version = if g("os_version").is_empty() {
        "16"
    } else {
        g("os_version")
    };
    let model = if g("device_type").is_empty() {
        "25053RT47C"
    } else {
        g("device_type")
    };
    let build = if g("build").is_empty() {
        "BP2A.250605.031.A3"
    } else {
        g("build")
    };
    format!(
        "com.phoenix.read/{PLAYBACK_V5_VERSION_CODE} (Linux; U; Android {os_version}; zh_CN; \
         {model}; Build/{build}; Cronet/TTNetVersion:8d40f833 2026-03-03 \
         QuicVersion:21ac1950 2025-11-18)"
    )
}

/// Query-free V5 player POST endpoint (`sign_playback` appends the signed query).
pub fn player_endpoint(base: &str) -> String {
    format!("{}{PLAYER_PATH}", origin(base))
}

/// Accept either a bare host ("example.com") or a full base URL
/// ("http://127.0.0.1:8080") so tests can point the engine at a local mock.
fn origin(raw: &str) -> String {
    if raw.starts_with("http://") || raw.starts_with("https://") {
        raw.trim_end_matches('/').to_string()
    } else {
        format!("https://{raw}")
    }
}

/// The model routes one resolution attempt may take.
///
/// The vendor plan is one primary host plus three alternates
/// (`PlayRetryPlan.hosts`). A pinned base collapses every route onto it and
/// disables the alternates, which is what an offline test or a local proxy
/// needs: nothing may leave the pinned origin.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Endpoints {
    pub ladder_base: String,
    pub video_tab_base: String,
    pub alt_hosts: Vec<String>,
}

impl Default for Endpoints {
    fn default() -> Self {
        Self::vendor()
    }
}

impl Endpoints {
    /// The vendor route table.
    pub fn vendor() -> Self {
        Self {
            ladder_base: format!("https://{LADDER_HOST}"),
            video_tab_base: format!("https://{}", ALT_MODEL_HOSTS[0]),
            alt_hosts: ALT_MODEL_HOSTS
                .iter()
                .map(|host| format!("https://{host}"))
                .collect(),
        }
    }

    /// Every route pinned to `base`, with no alternate hosts.
    pub fn pinned(base: &str) -> Self {
        let base = origin(base);
        Self {
            ladder_base: base.clone(),
            video_tab_base: base,
            alt_hosts: Vec::new(),
        }
    }

    /// Route table for a configured host or base URL.
    ///
    /// A full `http(s)://` base is pinned (a test or a local proxy: nothing may
    /// leave it). A bare host only replaces the ladder host, so the vendor
    /// fallback and alternates stay available in production.
    pub fn from_base(base: &str) -> Self {
        if base.starts_with("http://") || base.starts_with("https://") {
            return Self::pinned(base);
        }
        let mut vendor = Self::vendor();
        vendor.ladder_base = origin(base);
        vendor
    }
}

/// The platform `http.agent` Android reports (`System.getProperty("http.agent")`),
/// which the current-App ladder POST sends as its User-Agent.
pub fn system_http_agent(device: &BTreeMap<String, String>) -> String {
    let g = |k: &str| device.get(k).map(String::as_str).unwrap_or("");
    let os_version = if g("os_version").is_empty() {
        "16"
    } else {
        g("os_version")
    };
    let model = if g("device_type").is_empty() {
        "25053RT47C"
    } else {
        g("device_type")
    };
    let build = if g("build").is_empty() {
        "BP2A.250605.031.A3"
    } else {
        g("build")
    };
    format!("Dalvik/2.1.0 (Linux; U; Android {os_version}; {model} Build/{build})")
}

/// Query-free POST endpoint (`sign_playback` appends the signed query itself).
pub fn ladder_endpoint(base: &str) -> String {
    format!("{}{LADDER_PATH}", origin(base))
}

/// Query-free `video_tab` GET endpoint.
pub fn video_tab_endpoint(base: &str) -> String {
    format!("{}{VIDEO_TAB_PATH}", origin(base))
}

/// Single-episode VOD model endpoint (query is appended by the caller).
pub fn single_model_endpoint(base: &str) -> String {
    format!("{}{SINGLE_MODEL_PATH}", origin(base))
}

/// Query-free V5 single-episode model POST endpoint (the signed query is
/// appended by the signer).
pub fn v5_single_model_endpoint(base: &str) -> String {
    format!("{}{V5_SINGLE_MODEL_PATH}", origin(base))
}

fn with_query(base: &str, values: &[(String, String)]) -> String {
    let mut url = reqwest::Url::parse(base).expect("signed endpoint is a valid URL");
    for (k, v) in values {
        url.query_pairs_mut().append_pair(k, v);
    }
    url.to_string()
}

/// video_tab GET URL (MobilePlayback.videoTabRequest).
pub fn video_tab_url(host: &str, values: &[(String, String)]) -> String {
    with_query(&video_tab_endpoint(host), values)
}

/// Ladder POST URL (MobilePlayback.ladder, currentApp branch).
pub fn ladder_url(host: Option<&str>, values: &[(String, String)]) -> String {
    with_query(&ladder_endpoint(host.unwrap_or(LADDER_HOST)), values)
}
