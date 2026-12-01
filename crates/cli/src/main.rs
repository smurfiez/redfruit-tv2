// SPDX-License-Identifier: GPL-3.0-only
//! `hongguo-cli` — headless access to the Redfruit TV engine.
//!
//! Every network call goes through `redfruit_engine` (the engine owns all
//! upstream networking); this binary only parses arguments, prints results and
//! validates ids before touching the network.

use std::collections::BTreeMap;
use std::process::ExitCode;

use redfruit_engine::catalog::home;
use redfruit_engine::catalog::vendor;
use redfruit_engine::catalog::CatalogHosts;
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

/// Catalog host rotation, or the single mock upstream when `REDFRUIT_API_BASE`
/// is set (tests point it at a wiremock server; unset means the live rotation).
fn catalog_hosts() -> CatalogHosts {
    match std::env::var("REDFRUIT_API_BASE") {
        Ok(base) if !base.is_empty() => {
            CatalogHosts::new(vec![base.trim_end_matches('/').to_string()])
                .expect("a single override host is never empty")
        }
        _ => CatalogHosts::feed(),
    }
}

/// Recommendation tab path (the first screen of the feed).
const TAB: &str = home::TAB_PATH;

fn fetch_home(page: u32) -> Result<redfruit_engine::CatalogPage, String> {
    let client = build_http_client(8_000).map_err(|e| e.to_string())?;
    // Anonymous on purpose: the feed answers `110 ILLEGAL_ACCESS` when the
    // vendor's static `device_id` is attached without a registered identity.
    let device = std::collections::BTreeMap::new();
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    // The vendor answers a bare path with `100103 PARAM_INVALID`, so the request
    // is built by the same module the app uses (`catalog::vendor`).
    let hosts = catalog_hosts();
    let headers = vendor::catalog_headers(&[]);

    // Page 2+ needs the continuation context that only page 1's response carries
    // (`RecommendationFeed.cellFlow`). A one-shot process must therefore seed it.
    if page > 1 {
        let first = format!(
            "{TAB}?{}",
            vendor::encode_query(&vendor::tab_params(&device, now, 0, ""))
        );
        let seed = block_on(hosts.fetch_text_with(&client, &first, &headers))
            .map_err(|e| e.to_string())?;
        let flow = home::cell_flow_from(&seed)
            .ok_or_else(|| "page 1 carried no continuation context".to_string())?;
        let seen: Vec<String> = home_feed(&seed)
            .map(|p| p.items.into_iter().map(|c| c.id).collect())
            .unwrap_or_default();
        let params = vendor::cell_change_params(&device, now, 0, &flow, &seen);
        let path = format!("{}?{}", home::CELL_CHANGE_PATH, vendor::encode_query(&params));
        let body = block_on(hosts.fetch_text_with(&client, &path, &headers))
            .map_err(|e| e.to_string())?;
        return home::home_cell_feed(&body, page as i32).map_err(|e| e.to_string());
    }

    let path = format!(
        "{TAB}?{}",
        vendor::encode_query(&vendor::tab_params(&device, now, 0, ""))
    );
    let body =
        block_on(hosts.fetch_text_with(&client, &path, &headers)).map_err(|e| e.to_string())?;
    home_feed(&body).map_err(|e| e.to_string())
}

fn fetch_search(query: &str) -> Result<redfruit_engine::CatalogPage, String> {
    let client = build_http_client(8_000).map_err(|e| e.to_string())?;
    let mut device = std::collections::BTreeMap::new();
    // Search validates the registered guest identity, but a mock upstream
    // (`REDFRUIT_API_BASE`) answers anonymous requests and must stay offline.
    if std::env::var("REDFRUIT_API_BASE").is_err() {
        let registered =
            block_on(redfruit_engine::identity::register::register_new_with(&client))
                .map_err(|e| e.to_string())?;
        device.insert(
            "device_id".to_string(),
            registered.registered.device_id.clone(),
        );
        device.insert("iid".to_string(), registered.registered.install_id.clone());
        device.insert("cdid".to_string(), registered.identity.cdid.clone());
        device.insert(
            "openudid".to_string(),
            registered.identity.openudid.clone(),
        );
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let pairs = vendor::search_params(&device, now, query, 20, 0, "11");
    let device: Vec<(String, String)> = device.into_iter().collect();
    let base = format!(
        "{}/reading/bookapi/search/tab/v",
        upstream_base().trim_end_matches('/')
    );
    let (url, headers) = {
        let signer = vendor::signer(&device);
        vendor::signed_get_pairs(&signer, &base, &pairs, &device)
    };
    let fetch = block_on(RequestScope::foreground().sign_and_fetch_with(
        &client, &url, None, &headers,
    ))
    .map_err(|e| e.to_string())?;
    search_feed(&fetch.text).map_err(|e| e.to_string())
}

fn fetch_detail(series_id: &str) -> Result<redfruit_engine::SeriesDetail, String> {
    let client = build_http_client(8_000).map_err(|e| e.to_string())?;
    // Content endpoints answer a blank `200` unless the query is signed.
    let device: Vec<(String, String)> = Vec::new();
    let base = format!(
        "{}/reading/bookapi/multi-detail/v1/",
        upstream_base().trim_end_matches('/')
    );
    let signer = vendor::signer(&device);
    let (url, headers) = vendor::signed_get(
        &signer,
        &base,
        &[("book_id", series_id.to_string()), ("book_type", "2".to_string())],
        &device,
    );
    let fetch = block_on(RequestScope::foreground().sign_and_fetch_with(
        &client, &url, None, &headers,
    ))
    .map_err(|e| e.to_string())?;
    let mut detail = detail_merge(&fetch.text).map_err(|e| e.to_string())?;
    // The episode directory comes from the player read, not `multi-detail`.
    // Skipped against a mock upstream so tests stay offline.
    if detail.episodes.is_empty() && std::env::var("REDFRUIT_API_BASE").is_err() {
        let registration = block_on(redfruit_engine::identity::register::register_new_with(
            &client,
        ))
        .map_err(|e| e.to_string())?;
        let mut guest = std::collections::BTreeMap::new();
        guest.insert(
            "device_id".to_string(),
            registration.registered.device_id.clone(),
        );
        guest.insert(
            "iid".to_string(),
            registration.registered.install_id.clone(),
        );
        guest.insert("cdid".to_string(), registration.identity.cdid.clone());
        guest.insert(
            "openudid".to_string(),
            registration.identity.openudid.clone(),
        );
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let pairs = vendor::catalog_params(&guest, now);
        let payload = vendor::series_body(series_id);
        let series_base = format!(
            "{}/novel/player/video_detail/v1/",
            upstream_base().trim_end_matches('/')
        );
        let guest_vec: Vec<(String, String)> = guest.into_iter().collect();
        let (series_url, series_headers) = {
            let signer = vendor::signer(&guest_vec);
            vendor::signed_post(&signer, &series_base, &pairs, &payload, &guest_vec)
        };
        if let Ok(series_fetch) = block_on(RequestScope::foreground().sign_and_fetch_with(
            &client,
            &series_url,
            Some(&payload),
            &series_headers,
        )) {
            if let Ok(episodes) =
                redfruit_engine::catalog::detail::episodes_from_series(&series_fetch.text)
            {
                if !episodes.is_empty() {
                    detail.total_episodes = detail.total_episodes.max(episodes.len() as u32);
                    detail.episodes = episodes;
                }
            }
        }
    }
    Ok(detail)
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

fn block_on<F: std::future::Future>(future: F) -> F::Output {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("failed to start tokio runtime");
    runtime.block_on(future)
}
