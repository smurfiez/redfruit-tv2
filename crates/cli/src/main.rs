// SPDX-License-Identifier: GPL-3.0-only
//! `hongguo-cli` — headless access to the Redfruit TV engine.
//!
//! Every network call goes through `redfruit_engine` (the engine owns all
//! upstream networking); this binary only parses arguments, prints results and
//! validates ids before touching the network.

use std::collections::BTreeMap;
use std::process::ExitCode;

use redfruit_engine::catalog::{detail_merge, home_feed, search_feed};
use redfruit_engine::http::build_http_client;
use redfruit_engine::identity::register;
use redfruit_engine::playback::{candidates_for, endpoint, model, pick};
use redfruit_engine::scope::RequestScope;

const USAGE: &str = "\
hongguo-cli — Redfruit TV engine command line

USAGE:
    hongguo-cli <COMMAND> [OPTIONS]

COMMANDS:
    resolve <VIDEO_ID>     Resolve a playable stream for one video id
    home                   Fetch the home catalog feed
    search <QUERY>         Search the catalog
    detail <SERIES_ID>     Fetch one series detail with its episode list
    register               Register a fresh anonymous device identity
    help                   Show this message

OPTIONS:
    --json                    Print machine-readable JSON
    --quality <480|720|1080>  Preferred max quality for `resolve` (default 1080)
    --no-hevc                 Do not prefer HEVC renditions
    --page <N>                Page number for `home` (default 1)
";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("{message}");
            ExitCode::from(2)
        }
    }
}

fn run(args: &[String]) -> Result<(), String> {
    let Some(command) = args.first() else {
        print!("{USAGE}");
        return Ok(());
    };

    if matches!(command.as_str(), "help" | "--help" | "-h") {
        print!("{USAGE}");
        return Ok(());
    }

    let rest = &args[1..];
    let json = rest.iter().any(|flag| flag == "--json");
    let no_hevc = rest.iter().any(|flag| flag == "--no-hevc");

    match command.as_str() {
        "home" => {
            let page = flag_value(rest, "--page")
                .map(|raw| parse_u32("--page", &raw))
                .transpose()?
                .unwrap_or(1);
            let feed = fetch_home(page)?;
            if json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&feed).map_err(|e| e.to_string())?
                );
            } else {
                println!("{} series (page {})", feed.items.len(), feed.page);
                for card in &feed.items {
                    println!("  {}  {}", card.id, card.title);
                }
                println!("more: {}", feed.has_more);
            }
            Ok(())
        }
        "register" => {
            let registration = block_on(register::register_new()).map_err(|e| e.to_string())?;
            if json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&serde_json::json!({
                        "device_id": registration.identity.device_id,
                        "install_id": registration.identity.install_id,
                        "cdid": registration.identity.cdid,
                        "openudid": registration.identity.openudid,
                        "new_user": registration.registered.new_user,
                        "device_token": registration.registered.device_token,
                        "cookies": registration.registered.cookies,
                    }))
                    .map_err(|e| e.to_string())?
                );
            } else {
                println!("device_id: {}", registration.identity.device_id);
                println!("install_id: {}", registration.identity.install_id);
                println!("cdid: {}", registration.identity.cdid);
                println!(
                    "cookies: {:?}",
                    registration
                        .registered
                        .cookies
                        .iter()
                        .map(|(name, _)| name)
                        .collect::<Vec<_>>()
                );
            }
            Ok(())
        }
        "search" => {
            let query = rest
                .iter()
                .find(|arg| !arg.starts_with("--"))
                .ok_or_else(|| "search: missing <QUERY>".to_string())?;
            let feed = fetch_search(query)?;
            if json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&feed).map_err(|e| e.to_string())?
                );
            } else {
                println!("{} results for {query}", feed.items.len());
                for card in &feed.items {
                    println!("  {}  {}", card.id, card.title);
                }
            }
            Ok(())
        }
        "detail" => {
            let series_id = rest
                .iter()
                .find(|arg| !arg.starts_with("--"))
                .ok_or_else(|| "detail: missing <SERIES_ID>".to_string())?;
            validate_numeric_id("series id", series_id)?;
            let detail = fetch_detail(series_id)?;
            if json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&detail).map_err(|e| e.to_string())?
                );
            } else {
                println!("{} ({})", detail.title, detail.status_label);
                println!("  {} episodes", detail.episodes.len());
                if let Some(producer) = &detail.producer {
                    println!("  producer: {} ({})", producer.name, producer.id);
                }
                for episode in detail.episodes.iter().take(10) {
                    println!("  {:>3}. {}  {}", episode.number, episode.id, episode.title);
                }
            }
            Ok(())
        }
        "resolve" => {
            let video_id = rest
                .iter()
                .find(|arg| !arg.starts_with("--"))
                .ok_or_else(|| "resolve: missing <VIDEO_ID>".to_string())?;
            validate_numeric_id("video id", video_id)?;
            let max_quality = flag_value(rest, "--quality")
                .map(|raw| parse_u32("--quality", &raw))
                .transpose()?
                .unwrap_or(1080);
            let stream = resolve_stream(video_id, max_quality, !no_hevc)?;
            if json {
                let payload = serde_json::json!({
                    "url": stream.url,
                    "quality": stream.quality,
                    "key": stream.key,
                    "backup_url": stream.backup_url,
                });
                println!(
                    "{}",
                    serde_json::to_string_pretty(&payload).map_err(|e| e.to_string())?
                );
            } else {
                println!("{}", stream.url);
                println!("  quality {}", stream.quality);
            }
            Ok(())
        }
        other => Err(format!("unknown command: {other}\n\n{USAGE}")),
    }
}

fn flag_value(args: &[String], flag: &str) -> Option<String> {
    let index = args.iter().position(|arg| arg == flag)?;
    args.get(index + 1).cloned()
}

fn parse_u32(flag: &str, raw: &str) -> Result<u32, String> {
    raw.parse::<u32>()
        .map_err(|_| format!("{flag}: expected a number, got {raw:?}"))
}

/// Reject anything that is not a plain decimal id *before* any network call.
fn validate_numeric_id(label: &str, raw: &str) -> Result<(), String> {
    if !raw.is_empty() && raw.chars().all(|c| c.is_ascii_digit()) {
        return Ok(());
    }
    Err(format!("{label} must be numeric, got {raw:?}"))
}

fn device() -> BTreeMap<String, String> {
    redfruit_engine::identity::device::default_device()
}

/// Upstream base for catalog calls. Tests point this at a local mock server so
/// the fetch-and-parse path is exercised without touching the real network.
fn upstream_base() -> String {
    std::env::var("REDFRUIT_API_BASE")
        .unwrap_or_else(|_| format!("https://{}", endpoint::PRIMARY_MODEL_HOST))
}

/// Upstream host used for the playback ladder POST.
fn model_base() -> String {
    std::env::var("REDFRUIT_MODEL_BASE").unwrap_or_else(|_| "reading.snssdk.com".to_string())
}

fn fetch_home(page: u32) -> Result<redfruit_engine::CatalogPage, String> {
    let client = build_http_client(8_000).map_err(|e| e.to_string())?;
    let scope = RequestScope::foreground();
    let url = format!(
        "{}/reading/bookapi/bookmall/tab/v1/?page={}",
        upstream_base().trim_end_matches('/'),
        page
    );
    let body = block_on(scope.sign_and_fetch(&client, &url, None)).map_err(|e| e.to_string())?;
    home_feed(&body).map_err(|e| e.to_string())
}

fn fetch_search(query: &str) -> Result<redfruit_engine::CatalogPage, String> {
    let client = build_http_client(8_000).map_err(|e| e.to_string())?;
    let scope = RequestScope::foreground();
    let url = format!(
        "{}/reading/bookapi/search/page/v1/?query={}&aid=8662",
        upstream_base().trim_end_matches('/'),
        urlencode(query)
    );
    let body = block_on(scope.sign_and_fetch(&client, &url, None)).map_err(|e| e.to_string())?;
    search_feed(&body).map_err(|e| e.to_string())
}

fn fetch_detail(series_id: &str) -> Result<redfruit_engine::SeriesDetail, String> {
    let client = build_http_client(8_000).map_err(|e| e.to_string())?;
    let scope = RequestScope::foreground();
    let url = format!(
        "{}/reading/bookapi/multi-detail/v1/?book_id={}&aid=8662",
        upstream_base().trim_end_matches('/'),
        series_id
    );
    let body = block_on(scope.sign_and_fetch(&client, &url, None)).map_err(|e| e.to_string())?;
    detail_merge(&body).map_err(|e| e.to_string())
}

fn resolve_stream(
    video_id: &str,
    max_quality: u32,
    prefer_hevc: bool,
) -> Result<redfruit_engine::playback::StreamInfo, String> {
    let client = build_http_client(8_000).map_err(|e| e.to_string())?;
    let scope = RequestScope::foreground();
    let values = endpoint::query_current_app(&device());
    let model_base = model_base();
    let url = endpoint::ladder_url(Some(&model_base), &values);
    let payload = serde_json::json!({ "video_id": video_id }).to_string();
    let body =
        block_on(scope.sign_and_fetch(&client, &url, Some(&payload))).map_err(|e| e.to_string())?;
    let value: serde_json::Value =
        serde_json::from_str(&body).map_err(|e| format!("invalid model: {e}"))?;
    let data = value
        .get("data")
        .ok_or_else(|| "ladder response has no data".to_string())?;
    let video_model =
        model(data, video_id).ok_or_else(|| "no video model in response".to_string())?;
    let rows = candidates_for(&video_model, prefer_hevc);
    pick(&rows, max_quality as i32).map_err(|e| e.to_string())
}

fn urlencode(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for byte in raw.as_bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(*byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

fn block_on<F: std::future::Future>(future: F) -> F::Output {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("failed to start tokio runtime");
    runtime.block_on(future)
}
