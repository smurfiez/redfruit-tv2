// SPDX-License-Identifier: GPL-3.0-only
// Playback endpoint URL construction (video_tab GET + ladder POST).
// Port of MobilePlayback.kt (hongguoTV commit 101dc55). GPL-3.0-only.

use std::collections::BTreeMap;

pub const PRIMARY_MODEL_HOST: &str = "api5-normal-sinfonlinea.fqnovel.com";

/// Query values for the current-app (v5) protocol (MobilePlayback.query currentApp=true).
pub fn query_current_app(device: &BTreeMap<String, String>) -> Vec<(String, String)> {
    let g = |k: &str| device.get(k).cloned().unwrap_or_default();
    vec![
        ("aid".into(), "8662".into()),
        ("app_name".into(), "novelread".into()),
        ("version_code".into(), "74532".into()),
        ("version_name".into(), "7.4.5.32".into()),
        ("update_version_code".into(), "74532".into()),
        ("manifest_version_code".into(), "74532".into()),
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

/// Accept either a bare host ("example.com") or a full base URL
/// ("http://127.0.0.1:8080") so tests can point the engine at a local mock.
fn origin(raw: &str) -> String {
    if raw.starts_with("http://") || raw.starts_with("https://") {
        raw.trim_end_matches('/').to_string()
    } else {
        format!("https://{raw}")
    }
}

/// video_tab GET URL (MobilePlayback.videoTabRequest).
pub fn video_tab_url(host: &str, values: &[(String, String)]) -> String {
    let mut url = reqwest::Url::parse(&format!(
        "{}/reading/bookapi/video_tab/multi_video_model/v1/",
        origin(host)
    ))
    .unwrap();
    for (k, v) in values {
        url.query_pairs_mut().append_pair(k, v);
    }
    url.to_string()
}

/// Ladder POST URL (MobilePlayback.ladder, currentApp branch).
pub fn ladder_url(host: Option<&str>, values: &[(String, String)]) -> String {
    let raw = host.unwrap_or("reading.snssdk.com");
    let mut url = reqwest::Url::parse(&format!(
        "{}/novel/player/multi_video_model/preload/v1",
        origin(raw)
    ))
    .unwrap();
    for (k, v) in values {
        url.query_pairs_mut().append_pair(k, v);
    }
    url.to_string()
}