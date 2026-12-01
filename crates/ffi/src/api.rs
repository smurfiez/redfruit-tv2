// SPDX-License-Identifier: GPL-3.0-only
//! Flutter-facing entry points (the only module FRB generates bindings for).

use crate::engine::{engine, ensure_engine};

/// Liveness probe used by the Dart seam and by codegen smoke checks.
pub fn ping() -> String {
    "pong".to_string()
}

/// FRB entry point: dispatch one engine call described by JSON.
///
/// `args` is a JSON object; the returned value is the JSON-encoded result.
pub async fn call(method: String, args: String) -> Result<String, String> {
    let args: serde_json::Value = if args.trim().is_empty() {
        serde_json::Value::Object(Default::default())
    } else {
        serde_json::from_str(&args).map_err(|e| format!("invalid args JSON: {e}"))?
    };

    ensure_engine();
    let engine = engine();
    let encoded = match method.as_str() {
        "init" => encode(
            engine
                .init(s(&args, "cache_dir"), opt(&args, "stored_device_json"))
                .await,
        )?,
        "home_feed" => encode(
            engine
                .home_feed(i32(&args, "page", 1), opt(&args, "cursor"))
                .await,
        )?,
        "discover_categories" => encode(engine.discover_categories().await)?,
        "discover_feed" => encode(
            engine
                .discover_feed(
                    s(&args, "category_id"),
                    opt(&args, "topic_id"),
                    i32(&args, "page", 1),
                    opt(&args, "cursor"),
                )
                .await,
        )?,
        "search" => encode(
            engine
                .search(s(&args, "query"), i32(&args, "page", 1))
                .await,
        )?,
        "suggest" => encode(engine.suggest(s(&args, "query")).await)?,
        "ranking" => encode(
            engine
                .ranking(s(&args, "board"), i32(&args, "page", 1))
                .await,
        )?,
        "series_detail" => encode(engine.series_detail(s(&args, "series_id")).await)?,
        "related_works" => encode(engine.related_works(s(&args, "series_id")).await)?,
        "producer_works" => encode(
            engine
                .producer_works(
                    s(&args, "producer_id"),
                    s(&args, "producer_name"),
                    i32(&args, "page", 1),
                )
                .await,
        )?,
        "resolve_stream" => encode(
            engine
                .resolve_stream(
                    s(&args, "video_id"),
                    b(&args, "supports_hevc", true),
                    u32(&args, "max_height", 1080),
                    b(&args, "speculative", false),
                )
                .await,
        )?,
        "start_stream_proxy" => encode(
            engine
                .start_stream_proxy(
                    s(&args, "video_id"),
                    i32(&args, "max_quality", 1080),
                    b(&args, "supports_hevc", true),
                    u32(&args, "max_height", 1080),
                )
                .await,
        )?,
        "prewarm_stream_proxy" => encode(
            engine
                .prewarm_stream_proxy(
                    s(&args, "video_id"),
                    i32(&args, "max_quality", 1080),
                    b(&args, "supports_hevc", true),
                    u32(&args, "max_height", 1080),
                )
                .await,
        )?,
        "stop_stream_proxy" => encode(engine.stop_stream_proxy(s(&args, "token")).await)?,
        "start_phone_input" => encode(engine.start_phone_input(s(&args, "lan_ipv4")).await)?,
        "poll_phone_input" => encode(engine.poll_phone_input(s(&args, "token")).await)?,
        "stop_phone_input" => encode(engine.stop_phone_input().await)?,
        "upload_cloud_progress" => encode(
            engine
                .upload_cloud_progress(
                    s(&args, "credentials_json"),
                    serde_json::from_value(args.get("progress").cloned().unwrap_or_default())
                        .map_err(|e| format!("invalid progress: {e}"))?,
                    u32(&args, "episode_count", 0),
                )
                .await,
        )?,
        "image_proxy_url" => encode(engine.image_proxy_url(s(&args, "raw_https_url")).await)?,
        "comments" => encode(
            engine
                .comments(
                    s(&args, "series_id"),
                    s(&args, "episode_id"),
                    opt(&args, "cursor"),
                )
                .await,
        )?,
        "timed_danmaku" => encode(
            engine
                .timed_danmaku(
                    s(&args, "series_id"),
                    s(&args, "episode_id"),
                    u64(&args, "start_ms", 0),
                    u64(&args, "duration_ms", 0),
                    opt(&args, "cursor"),
                )
                .await,
        )?,
        "qr_begin" => encode(engine.qr_begin().await)?,
        "qr_poll" => encode(engine.qr_poll(s(&args, "session_token")).await)?,
        "account_profile" => encode(engine.account_profile(s(&args, "credentials_json")).await)?,
        "cloud_favorites" => encode(engine.cloud_favorites(s(&args, "credentials_json")).await)?,
        "cloud_history" => encode(engine.cloud_history(s(&args, "credentials_json")).await)?,
        "cloud_reservations" => encode(
            engine
                .cloud_reservations(s(&args, "credentials_json"), b(&args, "online", true))
                .await,
        )?,
        "set_cloud_favorite" => encode(
            engine
                .set_cloud_favorite(
                    s(&args, "credentials_json"),
                    s(&args, "series_id"),
                    b(&args, "add", true),
                )
                .await,
        )?,
        "reserve_upcoming" => encode(
            engine
                .reserve_upcoming(s(&args, "credentials_json"), s(&args, "series_id"))
                .await,
        )?,
        "reset_device_identity" => encode(engine.reset_device_identity().await)?,
        "diagnostics_snapshot" => encode(engine.diagnostics_snapshot().await)?,
        "clear_image_cache" => encode(engine.clear_image_cache().await)?,
        other => Err(format!("unsupported engine method: {other}"))?,
    };
    Ok(encoded)
}

fn encode<T: serde::Serialize>(result: anyhow::Result<T>) -> Result<String, String> {
    let value = result.map_err(|e| e.to_string())?;
    serde_json::to_string(&value).map_err(|e| e.to_string())
}

fn s(args: &serde_json::Value, key: &str) -> String {
    args.get(key)
        .and_then(|v| v.as_str())
        .unwrap_or_default()
        .to_string()
}

fn opt(args: &serde_json::Value, key: &str) -> Option<String> {
    args.get(key)
        .and_then(|v| v.as_str())
        .map(|v| v.to_string())
}

fn i32(args: &serde_json::Value, key: &str, default: i32) -> i32 {
    args.get(key)
        .and_then(|v| v.as_i64())
        .map(|v| v as i32)
        .unwrap_or(default)
}

fn u32(args: &serde_json::Value, key: &str, default: u32) -> u32 {
    args.get(key)
        .and_then(|v| v.as_u64())
        .map(|v| v as u32)
        .unwrap_or(default)
}

fn u64(args: &serde_json::Value, key: &str, default: u64) -> u64 {
    args.get(key).and_then(|v| v.as_u64()).unwrap_or(default)
}

fn b(args: &serde_json::Value, key: &str, default: bool) -> bool {
    args.get(key).and_then(|v| v.as_bool()).unwrap_or(default)
}
