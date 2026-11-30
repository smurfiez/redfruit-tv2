// SPDX-License-Identifier: GPL-3.0-only
// V5 playback resolver: ladder request -> parse -> select.
// Port of MobilePlayback.ladder + PlaybackModels (hongguoTV commit 101dc55).
// GPL-3.0-only.

use super::endpoint::{ladder_url, query_current_app, PRIMARY_MODEL_HOST};
use super::parse::{check_status, model, renditions, StreamInfo};
use super::select::pick;
use crate::crypto::signer_v5::V5Signer;
use crate::error::EngineError;
use crate::identity::PlaybackDeviceSession;
use serde_json::json;
use std::collections::BTreeMap;

/// Pure resolution from an already-fetched model JSON: renditions -> pick.
pub fn resolve_model(model_json: &serde_json::Value, max_quality: i32) -> Result<StreamInfo, EngineError> {
    let rows = renditions(model_json);
    if rows.is_empty() {
        return Err(EngineError::NoPlayableSource);
    }
    let infos: Vec<StreamInfo> = rows
        .into_iter()
        .map(|r| StreamInfo { url: r.url, key: r.key, quality: r.quality.to_string(), backup_url: r.backup_url })
        .collect();
    pick(&infos, max_quality)
}

fn gz(data: &[u8]) -> Vec<u8> {
    use flate2::write::GzEncoder;
    use flate2::Compression;
    use std::io::Write;
    let mut e = GzEncoder::new(Vec::new(), Compression::default());
    e.write_all(data).unwrap();
    e.finish().unwrap()
}

/// Network resolution against a specific base URL (no query) — used by tests with wiremock.
pub async fn resolve_playback_at(
    http: &reqwest::Client,
    session: &PlaybackDeviceSession,
    base_url: &str,
    id: &str,
    max_quality: i32,
    now: i64,
) -> Result<StreamInfo, EngineError> {
    let profile = session.profile().await?;
    let dev: BTreeMap<String, String> = profile.values.iter().cloned().collect();
    let values = query_current_app(&dev);
    let payload = json!({
        "biz_param": {
            "detail_page_version": 0,
            "device_level": 4,
            "disable_digg_stat": false,
            "disable_video_relate_book": false,
            "need_all_video_definition": true,
            "need_mp4_align": false,
            "use_os_player": false,
            "use_server_dns": false,
            "video_platform": 1024,
        },
        "mixed_video_id_map": { "1004": [id] },
        "dr_scene": "preload",
    });
    let body = gz(payload.to_string().as_bytes());
    let signer = V5Signer::new(Box::new(move || now), dev.iter().map(|(k, v)| (k.clone(), v.clone())).collect::<Vec<_>>(), Box::new(|| 0.5), "synthetic".to_string());
    let signed = signer.sign_playback(base_url, &values, Some(&body), now);
    let mut req = http.post(&signed.url).body(body.clone());
    for (k, v) in &signed.headers {
        req = req.header(k, v);
    }
    let resp = http
        .execute(req.build().map_err(|e| EngineError::Http(e.to_string()))?)
        .await
        .map_err(|e| EngineError::Http(e.to_string()))?;
    let status = resp.status();
    let text = resp.text().await.map_err(|e| EngineError::Http(e.to_string()))?;
    if !status.is_success() {
        return Err(EngineError::UpstreamRejected { code: status.as_u16() as i32 });
    }
    if text.trim().is_empty() {
        return Err(EngineError::EmptyResponse);
    }
    let root: serde_json::Value =
        serde_json::from_str(&text).map_err(|_| EngineError::InvalidModel("invalid json".into()))?;
    check_status(&root)?;
    let data = root.get("data").ok_or_else(|| EngineError::InvalidModel("missing data".into()))?;
    let entries = data.get("1004").unwrap_or(data);
    let m = model(entries, id).ok_or(EngineError::NoPlayableSource)?;
    resolve_model(&m, max_quality)
}

/// Network resolution: build+sign the ladder request, POST, parse, select.
pub async fn resolve_playback(
    http: &reqwest::Client,
    session: &PlaybackDeviceSession,
    id: &str,
    max_quality: i32,
    now: i64,
    host: Option<&str>,
) -> Result<StreamInfo, EngineError> {
    let base = ladder_url(host.or(Some(PRIMARY_MODEL_HOST)), &[]);
    let base = base.split_once('?').map(|x| x.0).unwrap_or(&base).to_string();
    resolve_playback_at(http, session, &base, id, max_quality, now).await
}