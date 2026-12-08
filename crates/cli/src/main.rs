// SPDX-License-Identifier: GPL-3.0-only
//! `hongguo-cli` — headless access to the Redfruit TV engine.
//!
//! Every network call goes through `redfruit_engine` (the engine owns all
//! upstream networking); this binary only parses arguments, prints results and
//! validates ids before touching the network.

use std::collections::BTreeMap;
use std::process::ExitCode;
use std::sync::Arc;

use redfruit_engine::catalog::home;
use redfruit_engine::catalog::vendor;
use redfruit_engine::catalog::CatalogHosts;
use redfruit_engine::catalog::{detail_merge, home_feed, search_feed};
use redfruit_engine::http::{build_http_client, HttpClient, REQUEST_TIMEOUT_MS};
use redfruit_engine::identity::register;
use redfruit_engine::identity::{device, DeviceStore, MemoryDeviceStore, PlaybackDeviceSession};
use redfruit_engine::playback::resolver::diag::{
    probe_diag, register_diag_identity, DiagIdentity, DiagVariant,
};
use redfruit_engine::playback::{
    endpoint, select, DeviceCodecProfile, Endpoints, PlaybackResolver, StreamInfo, StreamLadder,
};
use redfruit_engine::scope::RequestScope;
use redfruit_engine::social::account::{
    profile as parse_account_profile, QrLogin, QrSession, PASSPORT_BASE,
};

const USAGE: &str = "\
hongguo-cli — Redfruit TV engine command line

USAGE:
    hongguo-cli <COMMAND> [OPTIONS]

COMMANDS:
    resolve <VIDEO_ID>     Resolve a playable stream for one video id
    probe-single <ID>      Probe only the single-episode VOD model route
    probe-diag <ID>        Send 1 diagnostic playback request and dump wire headers
    home                   Fetch the home catalog feed
    search <QUERY>         Search the catalog
    detail <SERIES_ID>     Fetch one series detail with its episode list
    ranking                Fetch one ranking board page
    ranking-boards         Fetch the ranking board selector (outer rows + inner boards)
    related <SERIES_ID>    Fetch related works for one series
    producer <ID> [NAME]   Fetch a producer's works (best-effort probes)
    discover               Fetch discover categories / feed
    danmaku <SERIES_ID> <EPISODE_ID>
                           Probe the timed-danmaku (commentapi) endpoint
    comments <SERIES_ID> <EPISODE_ID>
                           Probe the app-comment (commentapi) endpoint
    register               Register a fresh anonymous device identity
    account qr             Mint a QR login session (token, URL and expiry)
    account profile --cookie <COOKIE>
                           Fetch the signed cloud profile without printing the cookie
    help                   Show this message

OPTIONS:
    --json                    Print machine-readable JSON
    --quality <480|720|1080>  Preferred max quality for `resolve` (default 1080)
    --no-hevc                 Do not prefer HEVC renditions
    --page <N>                Page number for `home` / `ranking` (default 1)
    --board <SLUG>            Ranking content id for `ranking` (default: server default)
    --category <ID>           Category id for `discover` feed (best-effort filter)
    --cursor <CURSOR>         Pagination cursor for `discover` feed (offset:session_id)
    --pages <N>               Number of pages to fetch sequentially for `discover` (default 1)
    --raw                     Print the raw upstream body for `ranking` / `ranking-boards` / `related` / `discover` / `danmaku` / `comments`
    --start-ms <N>            Playback position for `danmaku` (default 0)
    --duration-ms <N>         Episode duration for `danmaku` (default 600000)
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
        "account" => {
            let subcommand = rest
                .first()
                .ok_or_else(|| "account: missing <qr|profile>".to_string())?;
            let account_args = &rest[1..];
            match subcommand.as_str() {
                "qr" => {
                    let session = fetch_account_qr_session()?;
                    if json {
                        println!(
                            "{}",
                            serde_json::to_string_pretty(&serde_json::json!({
                                "token": session.session_token,
                                "qr_url": session.qr_url,
                                "expires_at_ms": session.expires_at_ms,
                            }))
                            .map_err(|e| e.to_string())?
                        );
                    } else {
                        println!("token: {}", session.session_token);
                        println!("qr_url: {}", session.qr_url);
                        println!("expires_at_ms: {}", session.expires_at_ms);
                    }
                    Ok(())
                }
                "profile" => {
                    let cookie = flag_value(account_args, "--cookie")
                        .filter(|value| {
                            !value.trim().is_empty()
                                && !value.starts_with("--")
                                && value.contains('=')
                        })
                        .ok_or_else(|| {
                            "account profile: --cookie requires a non-empty name=value cookie"
                                .to_string()
                        })?;
                    let profile = fetch_account_profile(cookie.trim())?;
                    if profile.biz_user_id.is_empty() {
                        return Err(
                            "AccountNotProvisioned: log in once in the official App first"
                                .to_string(),
                        );
                    }
                    let user_id = if profile.user_id.is_empty() {
                        profile.biz_user_id
                    } else {
                        profile.user_id
                    };
                    if json {
                        println!(
                            "{}",
                            serde_json::to_string_pretty(&serde_json::json!({
                                "user_id": user_id,
                                "name": profile.name,
                                "avatar_url": profile.avatar_url,
                            }))
                            .map_err(|e| e.to_string())?
                        );
                    } else {
                        println!("user_id: {user_id}");
                        println!("name: {}", profile.name);
                        println!("avatar_url: {}", profile.avatar_url);
                    }
                    Ok(())
                }
                other => Err(format!("account: unknown command: {other}")),
            }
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
        "ranking" => {
            let page = flag_value(rest, "--page")
                .map(|raw| parse_u32("--page", &raw))
                .transpose()?
                .unwrap_or(1);
            let board = flag_value(rest, "--board").unwrap_or_default();
            let raw = rest.iter().any(|flag| flag == "--raw");
            let feed = fetch_ranking(&board, page, raw)?;
            if raw {
                // Body already printed by fetch_ranking; nothing more to do.
            } else if json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&feed).map_err(|e| e.to_string())?
                );
            } else {
                println!(
                    "{} series (board {:?}, page {})",
                    feed.items.len(),
                    board,
                    page
                );
                for card in &feed.items {
                    println!("  {}  {}", card.id, card.title);
                }
                println!("more: {}", feed.has_more);
            }
            Ok(())
        }
        "ranking-boards" => {
            let raw = rest.iter().any(|flag| flag == "--raw");
            let selector = fetch_ranking_boards(raw)?;
            if raw {
                // Body already printed by fetch_ranking_boards; nothing more to do.
            } else if json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&selector).map_err(|e| e.to_string())?
                );
            } else {
                println!(
                    "outer selected: {} ({} outer rows)",
                    selector.outer_selected_id,
                    selector.outer.len()
                );
                for board in &selector.outer {
                    println!(
                        "  {}  {}{}",
                        board.id,
                        board.label,
                        if board.selected { "  ←" } else { "" }
                    );
                }
                println!(
                    "inner boards under selected outer ({}):",
                    selector.inner.len()
                );
                for board in &selector.inner {
                    println!(
                        "  {}  {}{}",
                        board.id,
                        board.label,
                        if board.selected { "  ←" } else { "" }
                    );
                }
            }
            Ok(())
        }
        "related" => {
            let series_id = rest
                .iter()
                .find(|arg| !arg.starts_with("--"))
                .ok_or_else(|| "related: missing <SERIES_ID>".to_string())?;
            validate_numeric_id("series id", series_id)?;
            let raw = rest.iter().any(|flag| flag == "--raw");
            let works = fetch_related(series_id, raw)?;
            if raw {
                // Body already printed by fetch_related; nothing more to do.
            } else if json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&works).map_err(|e| e.to_string())?
                );
            } else {
                println!("{} related works for {series_id}", works.len());
                for work in &works {
                    println!(
                        "  {}  {} (season {:?})",
                        work.series.id, work.series.title, work.season_number
                    );
                }
            }
            Ok(())
        }
        "producer" => {
            let positional: Vec<String> = rest
                .iter()
                .filter(|arg| !arg.starts_with("--"))
                .cloned()
                .collect();
            let id = positional
                .first()
                .ok_or_else(|| "producer: missing <ID>".to_string())?
                .clone();
            validate_numeric_id("producer id", &id)?;
            let name = positional.get(1).cloned().unwrap_or_default();
            let raw = rest.iter().any(|flag| flag == "--raw");
            let (client, device) = register_guest()?;
            let now = cli_now_ms();
            let uw_path = format!("/novel/commentapi/user/profile/{id}/v1");
            if raw {
                let profile = signed_get_text(
                    &client,
                    &device,
                    "/reading/user/profile/get/v1/",
                    &vendor::profile_params(&device, now, &id),
                )?;
                println!("=== PROFILE (signed GET profile/get/v1, user_id={id}) ===\n{profile}\n");
                let tabs_body = serde_json::json!({
                    "aid": 8662, "comment_source": 1506,
                    "extra_param": {"enter_source": "12"},
                    "locate_album_id": "", "sort": "time_desc", "target_user_id": id
                });
                let tabs = signed_post_text(&client, &device, now, &uw_path, &tabs_body)?;
                println!("=== USER WORKS TABS (signed POST {uw_path}) ===\n{tabs}\n");
                for (t, s, label) in [
                    (11, 0, "11/0"),
                    (11, 11, "11/11"),
                    (8, 100, "8/100"),
                    (23, 22, "23/22"),
                    (8, 0, "8/0"),
                    (0, 0, "0/0"),
                ] {
                    let wb = serde_json::json!({
                        "comment_source": 1506, "count": 18, "cursor": "",
                        "extra_param": {"is_video_tab_comment": "1"},
                        "locate_post_id": "", "profile_user_type": 0,
                        "sort": "time_desc", "sub_tab_type": s, "tab_type": t,
                        "target_user_id": id
                    });
                    let w = signed_post_text(&client, &device, now, &uw_path, &wb)?;
                    println!("=== USER WORKS tab={label} ===\n{w}\n");
                }
                if !name.is_empty() {
                    let sr = signed_get_text(
                        &client,
                        &device,
                        "/reading/bookapi/search/tab/v1/",
                        &vendor::search_params(&device, now, &name, 20, 0, "11"),
                    )?;
                    println!("=== SEARCH name={name} (signed GET search/tab/v1) ===\n{sr}\n");
                }
                return Ok(());
            }
            let works = fetch_producer_works(&client, &device, now, &id, &name)?;
            if json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&works).map_err(|e| e.to_string())?
                );
            } else {
                println!("{} works for producer {id} ({name})", works.len());
                for w in &works {
                    println!("  {}  {} ({} eps)", w.id, w.title, w.episode_count);
                }
            }
            Ok(())
        }
        "discover" => {
            let raw = rest.iter().any(|flag| flag == "--raw");
            let (client, device) = register_guest()?;
            let now = cli_now_ms();
            if raw {
                for path in [
                    "/reading/distribution/category/landpage/v1/",
                    "/reading/distribution/category/landpage/v/",
                ] {
                    match signed_get_text(
                        &client,
                        &device,
                        path,
                        &vendor::catalog_params(&device, now),
                    ) {
                        Ok(body) => {
                            let len = body.len();
                            let sr = body.contains("selector_rows");
                            let vd = body.contains("video_data");
                            println!(
                                "=== GET {path} len={len} selector_rows={sr} video_data={vd} ==="
                            );
                            println!("{body}\n");
                        }
                        Err(e) => println!("=== GET {path} ERROR: {e} ===\n"),
                    }
                }
                for scene in ["", "short_drama", "category", "home", "discover"] {
                    let req = serde_json::json!({
                        "panel": {"req_scene": scene, "need_selector_panel": false, "req_type": "only_panel"},
                        "content": {"req_scene": scene, "offset": 0, "limit": 18, "need_selector_panel": false, "select_items": {}, "req_type": "only_content"}
                    });
                    match signed_post_text(
                        &client,
                        &device,
                        now,
                        "/reading/distribution/category/landpage/v1/",
                        &req,
                    ) {
                        Ok(b) => {
                            let len = b.len();
                            let sr = b.contains("selector_rows");
                            let vd = b.contains("video_data");
                            let code0 = b.contains("\"code\":0");
                            println!("=== POST v1 scene={scene:?} len={len} selector_rows={sr} video_data={vd} code0={code0} ===");
                            println!("{b}\n");
                        }
                        Err(e) => println!("=== POST v1 scene={scene:?} ERROR: {e} ===\n"),
                    }
                }
                // need_selector_panel:true may return selector_rows with the feed.
                let req_panel_true = serde_json::json!({
                    "panel": {"req_scene": "", "need_selector_panel": true, "req_type": "only_panel"},
                    "content": {"req_scene": "", "offset": 0, "limit": 18, "need_selector_panel": true, "select_items": {}, "req_type": "only_content"}
                });
                match signed_post_text(
                    &client,
                    &device,
                    now,
                    "/reading/distribution/category/landpage/v1/",
                    &req_panel_true,
                ) {
                    Ok(b) => {
                        let len = b.len();
                        let sr = b.contains("selector_rows");
                        let vd = b.contains("video_data");
                        println!("=== POST v1 need_selector_panel=true len={len} selector_rows={sr} video_data={vd} ===");
                        println!("{b}\n");
                    }
                    Err(e) => println!("=== POST v1 need_selector_panel=true ERROR: {e} ===\n"),
                }
                // panel-only (no content) — should return just the selector panel.
                let req_panel_only = serde_json::json!({
                    "panel": {"req_scene": "", "need_selector_panel": true, "req_type": "only_panel"}
                });
                match signed_post_text(
                    &client,
                    &device,
                    now,
                    "/reading/distribution/category/landpage/v1/",
                    &req_panel_only,
                ) {
                    Ok(b) => {
                        let len = b.len();
                        let sr = b.contains("selector_rows");
                        let vd = b.contains("video_data");
                        println!("=== POST v1 panel-only len={len} selector_rows={sr} video_data={vd} ===");
                        println!("{b}\n");
                    }
                    Err(e) => println!("=== POST v1 panel-only ERROR: {e} ===\n"),
                }
                // The category-front endpoint the SDK ParseCategoryFront reads.
                let path = "/reading/bookapi/new_category/front/v1/";
                match signed_get_text(
                    &client,
                    &device,
                    path,
                    &vendor::catalog_params(&device, now),
                ) {
                    Ok(body) => {
                        let len = body.len();
                        let sr = body.contains("selector_rows");
                        let ct = body.contains("category_tab_config");
                        println!("=== GET {path} len={len} selector_rows={sr} category_tab_config={ct} ===");
                        println!("{body}\n");
                    }
                    Err(e) => println!("=== GET {path} ERROR: {e} ===\n"),
                }
                return Ok(());
            }
            let cursor = flag_value(rest, "--cursor");
            let category = flag_value(rest, "--category");
            let pages = flag_value(rest, "--pages")
                .map(|raw| parse_u32("--pages", &raw))
                .transpose()?
                .unwrap_or(1)
                .max(1);
            let (categories, first_feed) =
                fetch_discover(&client, &device, now, cursor.as_deref())?;
            let mut all_pages = vec![first_feed];
            for _ in 1..pages {
                let Some(next) = all_pages.last().and_then(|p| p.next_cursor.as_deref()) else {
                    break;
                };
                if !all_pages.last().is_some_and(|p| p.has_more) {
                    break;
                }
                let (_, next_feed) =
                    fetch_discover_feed(&client, &device, cli_now_ms(), Some(next))?;
                all_pages.push(next_feed);
            }
            if json {
                let payload = serde_json::json!({
                    "categories": categories,
                    "category": category,
                    "feed": all_pages.first(),
                    "pages": all_pages,
                });
                println!(
                    "{}",
                    serde_json::to_string_pretty(&payload).map_err(|e| e.to_string())?
                );
            } else {
                println!("{} categories", categories.len());
                for tab in &categories {
                    println!("  {}  {}", tab.id, tab.label);
                }
                if let Some(cat) = &category {
                    println!(
                        "(category {cat} — best-effort: the live landpage ignores select_items)"
                    );
                }
                let mut seen = std::collections::BTreeSet::new();
                for (idx, feed) in all_pages.iter().enumerate() {
                    let mut new_count = 0usize;
                    for card in &feed.items {
                        if seen.insert(card.id.clone()) {
                            new_count += 1;
                        }
                    }
                    println!(
                        "page {} -> {} series ({} new), more: {}, next cursor: {:?}",
                        idx + 1,
                        feed.items.len(),
                        new_count,
                        feed.has_more,
                        feed.next_cursor
                    );
                    for card in &feed.items {
                        println!("  {}  {}", card.id, card.title);
                    }
                }
            }
            Ok(())
        }
        "danmaku" => {
            let positional: Vec<&String> =
                rest.iter().filter(|arg| !arg.starts_with("--")).collect();
            let series_id = positional
                .first()
                .ok_or_else(|| "danmaku: missing <SERIES_ID>".to_string())?
                .as_str();
            let episode_id = positional
                .get(1)
                .ok_or_else(|| "danmaku: missing <EPISODE_ID>".to_string())?
                .as_str();
            validate_numeric_id("series id", series_id)?;
            validate_numeric_id("episode id", episode_id)?;
            let start_ms = flag_value(rest, "--start-ms")
                .map(|raw| parse_u64("--start-ms", &raw))
                .transpose()?
                .unwrap_or(0);
            let duration_ms = flag_value(rest, "--duration-ms")
                .map(|raw| parse_u64("--duration-ms", &raw))
                .transpose()?
                .unwrap_or(600_000);
            let raw = rest.iter().any(|flag| flag == "--raw");
            probe_commentapi(
                series_id,
                episode_id,
                start_ms,
                duration_ms,
                raw,
                CommentProbe::Danmaku,
            )
        }
        "comments" => {
            let positional: Vec<&String> =
                rest.iter().filter(|arg| !arg.starts_with("--")).collect();
            let series_id = positional
                .first()
                .ok_or_else(|| "comments: missing <SERIES_ID>".to_string())?
                .as_str();
            let episode_id = positional
                .get(1)
                .ok_or_else(|| "comments: missing <EPISODE_ID>".to_string())?
                .as_str();
            validate_numeric_id("series id", series_id)?;
            validate_numeric_id("episode id", episode_id)?;
            let raw = rest.iter().any(|flag| flag == "--raw");
            probe_commentapi(series_id, episode_id, 0, 0, raw, CommentProbe::App)
        }
        "probe-diag" => {
            let video_id = rest
                .iter()
                .find(|arg| !arg.starts_with("--"))
                .ok_or_else(|| "probe-diag: missing <VIDEO_ID>".to_string())?;
            validate_numeric_id("video id", video_id)?;
            let variant_raw = flag_value(rest, "--variant")
                .ok_or_else(|| "probe-diag: missing --variant <NAME>".to_string())?;
            let variant = DiagVariant::parse(&variant_raw)?;
            let identity_file = flag_value(rest, "--identity-file");
            let cookie_override = flag_value(rest, "--cookie");
            // `--extra-id <ID>` appends episodes to the batch preload map
            // (DiagVariant::Preload only).
            let extra_ids: Vec<String> = rest
                .windows(2)
                .filter(|pair| pair[0] == "--extra-id")
                .map(|pair| pair[1].clone())
                .collect();
            for id in &extra_ids {
                validate_numeric_id("extra id", id)?;
            }
            run_probe_diag(
                video_id,
                variant,
                identity_file.as_deref(),
                cookie_override.as_deref(),
                &extra_ids,
            )?;
            Ok(())
        }
        "probe-single" => {
            let video_id = rest
                .iter()
                .find(|arg| !arg.starts_with("--"))
                .ok_or_else(|| "probe-single: missing <VIDEO_ID>".to_string())?;
            validate_numeric_id("video id", video_id)?;
            let max_quality = flag_value(rest, "--quality")
                .map(|raw| parse_u32("--quality", &raw))
                .transpose()?
                .unwrap_or(1080);
            let ladder = probe_single_stream(video_id, max_quality, !no_hevc)?;
            let profile = DeviceCodecProfile {
                supports_hevc: !no_hevc,
                max_height: 1080,
            };
            let chosen = select(&ladder.renditions, &profile, max_quality as i32)
                .ok_or_else(|| "resolver returned no playable rendition".to_string())?;
            let stream = StreamInfo::from(chosen);
            if json {
                let payload = serde_json::json!({
                    "url": stream.url,
                    "quality": stream.quality,
                    "key": stream.key,
                    "backup_url": stream.backup_url,
                    "route": ladder.route_used,
                    "renditions": ladder.renditions.len(),
                });
                println!(
                    "{}",
                    serde_json::to_string_pretty(&payload).map_err(|e| e.to_string())?
                );
            } else {
                println!(
                    "OK route={} renditions={}",
                    ladder.route_used,
                    ladder.renditions.len()
                );
                println!("{}", stream.url);
                println!("  quality {}", stream.quality);
            }
            Ok(())
        }
        "resolve-repeat" => {
            let video_id = rest
                .iter()
                .find(|arg| !arg.starts_with("--"))
                .ok_or_else(|| "resolve-repeat: missing <VIDEO_ID>".to_string())?;
            validate_numeric_id("video id", video_id)?;
            let max_quality = flag_value(rest, "--quality")
                .map(|raw| parse_u32("--quality", &raw))
                .transpose()?
                .unwrap_or(1080);
            let times = flag_value(rest, "--times")
                .map(|raw| parse_u32("--times", &raw))
                .transpose()?
                .unwrap_or(2);
            resolve_repeated(video_id, max_quality, !no_hevc, times)?;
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
            let ladder = resolve_stream(video_id, max_quality, !no_hevc)?;
            let profile = DeviceCodecProfile {
                supports_hevc: !no_hevc,
                max_height: 1080,
            };
            let chosen = select(&ladder.renditions, &profile, max_quality as i32)
                .ok_or_else(|| "resolver returned no playable rendition".to_string())?;
            let stream = StreamInfo::from(chosen);
            if json {
                let payload = serde_json::json!({
                    "url": stream.url,
                    "quality": stream.quality,
                    "key": stream.key,
                    "backup_url": stream.backup_url,
                    "route": ladder.route_used,
                    "renditions": ladder.renditions.len(),
                });
                println!(
                    "{}",
                    serde_json::to_string_pretty(&payload).map_err(|e| e.to_string())?
                );
            } else {
                println!(
                    "OK route={} renditions={}",
                    ladder.route_used,
                    ladder.renditions.len()
                );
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

fn parse_u64(flag: &str, raw: &str) -> Result<u64, String> {
    raw.parse::<u64>()
        .map_err(|_| format!("{flag}: expected a number, got {raw:?}"))
}

/// Reject anything that is not a plain decimal id *before* any network call.
fn validate_numeric_id(label: &str, raw: &str) -> Result<(), String> {
    if !raw.is_empty() && raw.chars().all(|c| c.is_ascii_digit()) {
        return Ok(());
    }
    Err(format!("{label} must be numeric, got {raw:?}"))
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

/// Anonymous device-register endpoint. Overridable via `REDFRUIT_DEVICE_BASE` so
/// tests (or a proxy) can point registration at a local server; mirrors the FFI.
fn device_base() -> String {
    std::env::var("REDFRUIT_DEVICE_BASE")
        .map(|base| device::url_with_base(&base))
        .unwrap_or_else(|_| device::url())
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
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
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
        let path = format!(
            "{}?{}",
            home::CELL_CHANGE_PATH,
            vendor::encode_query(&params)
        );
        let body =
            block_on(hosts.fetch_text_with(&client, &path, &headers)).map_err(|e| e.to_string())?;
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
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    let mut device = std::collections::BTreeMap::new();
    // Search validates the registered guest identity, but a mock upstream
    // (`REDFRUIT_API_BASE`) answers anonymous requests and must stay offline.
    if std::env::var("REDFRUIT_API_BASE").is_err() {
        let registered = block_on(redfruit_engine::identity::register::register_new_with(
            &client,
        ))
        .map_err(|e| e.to_string())?;
        device.insert(
            "device_id".to_string(),
            registered.registered.device_id.clone(),
        );
        device.insert("iid".to_string(), registered.registered.install_id.clone());
        device.insert("cdid".to_string(), registered.identity.cdid.clone());
        device.insert("openudid".to_string(), registered.identity.openudid.clone());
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
    let fetch =
        block_on(RequestScope::foreground().sign_and_fetch_with(&client, &url, None, &headers))
            .map_err(|e| e.to_string())?;
    search_feed(&fetch.text).map_err(|e| e.to_string())
}

fn fetch_detail(series_id: &str) -> Result<redfruit_engine::SeriesDetail, String> {
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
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
        &[
            ("book_id", series_id.to_string()),
            ("book_type", "2".to_string()),
        ],
        &device,
    );
    let fetch =
        block_on(RequestScope::foreground().sign_and_fetch_with(&client, &url, None, &headers))
            .map_err(|e| e.to_string())?;
    let mut detail = detail_merge(&fetch.text).map_err(|e| e.to_string())?;
    // `multi-detail` echoes a `series_id` that is not a valid `book_id`
    // (book 7711774188112972825 → series_id 7712095600141862927 → empty
    // detail). Every other surface keys on the book id, so the requested
    // id wins.
    detail.id = series_id.to_string();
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

fn fetch_ranking(
    board: &str,
    page: u32,
    raw: bool,
) -> Result<redfruit_engine::CatalogPage, String> {
    let body = fetch_ranking_cell_body(board, page)?;
    if raw {
        println!("{body}");
    }
    redfruit_engine::catalog::ranking::ranking_page(&body, page as i32).map_err(|e| e.to_string())
}

/// Fetch the parsed board selector (outer content rows + the selected outer's
/// inner boards) from the live ranking cell. `--raw` prints the upstream body.
fn fetch_ranking_boards(raw: bool) -> Result<redfruit_engine::catalog::RankSelector, String> {
    let body = fetch_ranking_cell_body("", 1)?;
    if raw {
        println!("{body}");
    }
    redfruit_engine::catalog::rank_selector_from(&body).map_err(|e| e.to_string())
}

/// Fetch one bookmall cell body (`/reading/bookapi/bookmall/cell/change/v1/`)
/// the way the `ranking` command does: a registered guest when
/// `REDFRUIT_API_BASE` is unset (live), anonymous when it points at a mock.
fn fetch_ranking_cell_body(board: &str, page: u32) -> Result<String, String> {
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    // A mock upstream (`REDFRUIT_API_BASE`) answers anonymously and stays offline;
    // the live ranking cell validates a registered guest identity.
    let mut device = std::collections::BTreeMap::new();
    if std::env::var("REDFRUIT_API_BASE").is_err() {
        let registered = block_on(redfruit_engine::identity::register::register_new_with(
            &client,
        ))
        .map_err(|e| e.to_string())?;
        device.insert("device_id".into(), registered.registered.device_id.clone());
        device.insert("iid".into(), registered.registered.install_id.clone());
        device.insert("cdid".into(), registered.identity.cdid.clone());
        device.insert("openudid".into(), registered.identity.openudid.clone());
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let offset = i64::from(page.max(1) - 1) * 20;
    let pairs = vendor::short_rank_params(&device, now, board, "", offset, &[], "");
    let device_vec: Vec<(String, String)> = device.into_iter().collect();
    let base = format!(
        "{}/reading/bookapi/bookmall/cell/change/v1/",
        upstream_base().trim_end_matches('/')
    );
    let (url, headers) = {
        let signer = vendor::signer(&device_vec);
        vendor::signed_get_pairs(&signer, &base, &pairs, &device_vec)
    };
    let fetch =
        block_on(RequestScope::foreground().sign_and_fetch_with(&client, &url, None, &headers))
            .map_err(|e| e.to_string())?;
    Ok(fetch.text)
}

fn fetch_related(
    series_id: &str,
    raw: bool,
) -> Result<Vec<redfruit_engine::catalog::RelatedWork>, String> {
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    let mut device = std::collections::BTreeMap::new();
    if std::env::var("REDFRUIT_API_BASE").is_err() {
        let registered = block_on(redfruit_engine::identity::register::register_new_with(
            &client,
        ))
        .map_err(|e| e.to_string())?;
        device.insert("device_id".into(), registered.registered.device_id.clone());
        device.insert("iid".into(), registered.registered.install_id.clone());
        device.insert("cdid".into(), registered.identity.cdid.clone());
        device.insert("openudid".into(), registered.identity.openudid.clone());
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let session_uuid = vendor::random_session_uuid();
    let pairs = vendor::plan_params(
        &device,
        now,
        "select_panel_recommend",
        series_id,
        &session_uuid,
    );
    let device_vec: Vec<(String, String)> = device.into_iter().collect();
    let base = format!(
        "{}/reading/bookapi/plan/v1/",
        upstream_base().trim_end_matches('/')
    );
    let (url, headers) = {
        let signer = vendor::signer(&device_vec);
        vendor::signed_get_pairs(&signer, &base, &pairs, &device_vec)
    };
    let fetch =
        block_on(RequestScope::foreground().sign_and_fetch_with(&client, &url, None, &headers))
            .map_err(|e| e.to_string())?;
    if raw {
        println!("{}", fetch.text);
    }
    let works = redfruit_engine::catalog::parse_related(&fetch.text, series_id)
        .map_err(|e| e.to_string())?;
    Ok(redfruit_engine::catalog::order_by_season(works))
}

fn fetch_account_qr_session() -> Result<QrSession, String> {
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    let base =
        std::env::var("REDFRUIT_PASSPORT_BASE").unwrap_or_else(|_| PASSPORT_BASE.to_string());
    let login = block_on(QrLogin::begin(&client, &base)).map_err(|e| e.to_string())?;
    Ok(login.session())
}

fn fetch_account_profile(
    cookie: &str,
) -> Result<redfruit_engine::social::account::AccountProfile, String> {
    let (client, registered_device) = register_guest()?;
    let mut device = device::default_device();
    device.extend(registered_device);
    let pairs =
        vendor::catalog_params_with_version(&device, cli_now_ms(), vendor::CLOUD_GET_VERSION);
    let device_values = device_vec(&device);
    let base = format!(
        "{}{}",
        upstream_base().trim_end_matches('/'),
        "/reading/user/info/v1/"
    );
    let (url, mut headers) = {
        let signer = vendor::signer(&device_values);
        vendor::signed_get_pairs(&signer, &base, &pairs, &device_values)
    };
    headers.push(("Cookie".to_string(), cookie.to_string()));
    let fetch =
        block_on(RequestScope::foreground().sign_and_fetch_with(&client, &url, None, &headers))
            .map_err(|e| e.to_string())?;
    if fetch.text.trim().is_empty() {
        return Err("cloud profile upstream returned an empty response".to_string());
    }
    parse_account_profile(&fetch.text).map_err(|e| e.to_string())
}

fn register_guest() -> Result<(HttpClient, BTreeMap<String, String>), String> {
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    let mut device = BTreeMap::new();
    if std::env::var("REDFRUIT_API_BASE").is_err() {
        let registered =
            block_on(register::register_new_with(&client)).map_err(|e| e.to_string())?;
        device.insert("device_id".into(), registered.registered.device_id.clone());
        device.insert("iid".into(), registered.registered.install_id.clone());
        device.insert("cdid".into(), registered.identity.cdid.clone());
        device.insert("openudid".into(), registered.identity.openudid.clone());
    }
    Ok((client, device))
}

fn device_vec(device: &BTreeMap<String, String>) -> Vec<(String, String)> {
    device.iter().map(|(k, v)| (k.clone(), v.clone())).collect()
}

fn cli_now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn signed_get_text(
    client: &HttpClient,
    device: &BTreeMap<String, String>,
    path: &str,
    pairs: &[(String, String)],
) -> Result<String, String> {
    let dv = device_vec(device);
    let base = format!("{}{}", upstream_base().trim_end_matches('/'), path);
    let (url, headers) = {
        let signer = vendor::signer(&dv);
        vendor::signed_get_pairs(&signer, &base, pairs, &dv)
    };
    let fetch =
        block_on(RequestScope::foreground().sign_and_fetch_with(client, &url, None, &headers))
            .map_err(|e| e.to_string())?;
    Ok(fetch.text)
}

fn signed_post_text(
    client: &HttpClient,
    device: &BTreeMap<String, String>,
    now: i64,
    path: &str,
    body: &serde_json::Value,
) -> Result<String, String> {
    let dv = device_vec(device);
    let pairs = vendor::catalog_params(device, now);
    let base = format!("{}{}", upstream_base().trim_end_matches('/'), path);
    let body_str = body.to_string();
    let (url, headers) = {
        let signer = vendor::signer(&dv);
        vendor::signed_post(&signer, &base, &pairs, &body_str, &dv)
    };
    let fetch = block_on(RequestScope::foreground().sign_and_fetch_with(
        client,
        &url,
        Some(&body_str),
        &headers,
    ))
    .map_err(|e| e.to_string())?;
    Ok(fetch.text)
}

/// Sign and POST a body supplied as a JSON string. The vendor body builders
/// return `String`, while [`signed_post_text`] takes `&Value`; round-trip once.
fn signed_post_str(
    client: &HttpClient,
    device: &BTreeMap<String, String>,
    now: i64,
    path: &str,
    body: &str,
) -> Result<String, String> {
    let value: serde_json::Value = serde_json::from_str(body).map_err(|e| e.to_string())?;
    signed_post_text(client, device, now, path, &value)
}

fn fetch_producer_works(
    client: &HttpClient,
    device: &BTreeMap<String, String>,
    now: i64,
    id: &str,
    name: &str,
) -> Result<Vec<redfruit_engine::catalog::SeriesCard>, String> {
    // The detail screen's producer `media_id` is *not* a profile user id — its
    // profile resolves to a placeholder `用户…` account with no 剧作 tab. Resolve
    // the real account from a name search's celebrity cell; fall back to the
    // supplied id when the name is missing or yields no celebrity match.
    let mut user_id = id.to_string();
    if !name.trim().is_empty() {
        let pairs = vendor::search_params(device, now, name, 20, 0, "11");
        let search = signed_get_text(client, device, "/reading/bookapi/search/tab/v1/", &pairs)?;
        if let Some(resolved) = redfruit_engine::catalog::parse_celebrity_user_id(&search, name) {
            user_id = resolved;
        }
    }

    // Find the 剧作 tab (defaults to 11 / 0 when the tabs call fails or the
    // studio has no sub-tabs), then read one page of its works.
    let works_path = vendor::user_works_path(&user_id);
    let (tab_type, sub_tab_type) = {
        let tabs_body = vendor::user_works_tabs_body(&user_id);
        match signed_post_str(client, device, now, &works_path, &tabs_body) {
            Ok(raw) => redfruit_engine::catalog::parse_works_tab(&raw).unwrap_or((11, 0)),
            Err(_) => (11, 0),
        }
    };
    let items_body = vendor::user_works_body(&user_id, "", tab_type, sub_tab_type);
    let raw = signed_post_str(client, device, now, &works_path, &items_body)?;
    let (works, _has_more) =
        redfruit_engine::catalog::parse_user_works(&raw).map_err(|e| e.to_string())?;
    if !works.is_empty() {
        return Ok(works);
    }

    // Best-effort fallback: a studio whose person page exposes no works still
    // surfaces its catalogue via a name search verified against the producer
    // name (credits are empty because the unsigned producer/works endpoint no
    // longer answers).
    let pairs = vendor::search_params(device, now, name, 20, 0, "11");
    let search = signed_get_text(client, device, "/reading/bookapi/search/tab/v1/", &pairs)?;
    let credits = redfruit_engine::catalog::Credits::default();
    let expected = redfruit_engine::catalog::Producer {
        id: id.to_string(),
        name: name.to_string(),
    };
    let found = redfruit_engine::catalog::producer_works(
        &search,
        &expected,
        &credits,
        redfruit_engine::catalog::SearchKind::Short,
        1,
    )
    .map_err(|e| e.to_string())?;
    Ok(found.works)
}

fn fetch_discover(
    client: &HttpClient,
    device: &BTreeMap<String, String>,
    now: i64,
    cursor: Option<&str>,
) -> Result<(Vec<home::CategoryTab>, home::CatalogPage), String> {
    // Category tabs come from the signed category-front endpoint
    // (`data.category_tab_config.tab_list[]`); the unsigned landpage answers
    // with a blank 200.
    let cat_body = signed_get_text(
        client,
        device,
        vendor::CATEGORY_FRONT_PATH,
        &vendor::catalog_params(device, now),
    )?;
    let categories = home::categories_from(&cat_body).map_err(|e| e.to_string())?;
    let (_, page) = fetch_discover_feed(client, device, now, cursor)?;
    Ok((categories, page))
}

fn fetch_discover_feed(
    client: &HttpClient,
    device: &BTreeMap<String, String>,
    now: i64,
    cursor: Option<&str>,
) -> Result<(String, home::CatalogPage), String> {
    // The feed is a signed POST to the landpage. The cursor encodes
    // "offset:session_id" so the next page resumes on the same feed session; a
    // missing cursor starts at offset 0.
    let (offset, session_id) = match cursor {
        Some(raw) => {
            let mut parts = raw.splitn(2, ':');
            let offset = parts
                .next()
                .and_then(|s| s.parse::<i64>().ok())
                .unwrap_or(0);
            let session = parts.next().unwrap_or("").to_string();
            (offset, session)
        }
        None => (0, String::new()),
    };
    let body = vendor::short_filter_body(offset, 18, &session_id);
    let raw = signed_post_str(client, device, now, vendor::DISCOVER_LANDPAGE_PATH, &body)?;
    let mut page = home::discover_page(&raw, 1).map_err(|e| e.to_string())?;
    if page.has_more {
        if let Ok(value) = serde_json::from_str::<serde_json::Value>(&raw) {
            if let Some(session) = value
                .get("data")
                .and_then(|d| d.get("session_id"))
                .and_then(|s| s.as_str())
            {
                let next = page.next_cursor.clone().unwrap_or_else(|| "0".to_string());
                page.next_cursor = Some(format!("{next}:{session}"));
            }
        }
    }
    Ok((raw, page))
}

/// Resolve one video id through the engine's V5 playback resolver, mirroring
/// the FFI `RealEngine::ladder` setup: a fresh in-memory device store, the
/// vendor device-register URL, the configured model route table and a
/// foreground scope.
fn resolve_stream(
    video_id: &str,
    max_quality: u32,
    prefer_hevc: bool,
) -> Result<StreamLadder, String> {
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(None));
    let session = PlaybackDeviceSession::new(store, device_base());
    let endpoints = Endpoints::from_base(&model_base());
    let resolver = PlaybackResolver::with_endpoints(&session, &client, endpoints);
    let profile = DeviceCodecProfile {
        supports_hevc: prefer_hevc,
        max_height: 1080,
    };
    block_on(resolver.resolve(
        &RequestScope::foreground(),
        video_id,
        profile,
        max_quality as i32,
        false,
    ))
    .map_err(|e| e.to_string())
}

fn probe_single_stream(
    video_id: &str,
    max_quality: u32,
    prefer_hevc: bool,
) -> Result<StreamLadder, String> {
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(None));
    let session = PlaybackDeviceSession::new(store, device_base());
    let endpoints = Endpoints::from_base(&model_base());
    let resolver = PlaybackResolver::with_endpoints(&session, &client, endpoints);
    let profile = DeviceCodecProfile {
        supports_hevc: prefer_hevc,
        max_height: 1080,
    };
    block_on(resolver.probe_single(
        &RequestScope::foreground(),
        video_id,
        profile,
        max_quality as i32,
    ))
    .map_err(|e| e.to_string())
}

fn run_probe_diag(
    video_id: &str,
    variant: DiagVariant,
    identity_file: Option<&str>,
    cookie_override: Option<&str>,
    extra_ids: &[String],
) -> Result<(), String> {
    let diag_id: DiagIdentity = match identity_file {
        Some(path) if std::path::Path::new(path).exists() => {
            let raw = std::fs::read_to_string(path)
                .map_err(|e| format!("failed to read identity file {path}: {e}"))?;
            serde_json::from_str(&raw).map_err(|e| format!("invalid identity file {path}: {e}"))?
        }
        _ => {
            let reg = block_on(register_diag_identity(&device_base(), variant))
                .map_err(|e| format!("registration failed: {e}"))?;
            if let Some(path) = identity_file {
                let json = serde_json::to_string_pretty(&reg).map_err(|e| e.to_string())?;
                std::fs::write(path, json)
                    .map_err(|e| format!("failed to write identity file {path}: {e}"))?;
            }
            reg
        }
    };

    let report = block_on(probe_diag(
        &model_base(),
        video_id,
        variant,
        &diag_id,
        cookie_override,
        extra_ids,
    ))
    .map_err(|e| e.to_string())?;

    println!(
        "variant={} target={} {} http={} status={}",
        report.variant, report.method, report.target, report.http_version, report.status
    );
    println!(
        "identity: device_id={} install_id={} has_device_token={} reg_cookies={:?}",
        diag_id.device_id,
        diag_id.install_id,
        !diag_id.device_token.is_empty(),
        diag_id
            .cookies
            .iter()
            .map(|(k, _)| k.as_str())
            .collect::<Vec<_>>()
    );
    if !report.cookie_names_sent.is_empty() || !report.extra_headers_sent.is_empty() {
        println!(
            "sent_extras: cookies={:?} headers={:?}",
            report.cookie_names_sent, report.extra_headers_sent
        );
    }
    println!("response_headers ({}):", report.headers.len());
    for (name, value) in &report.headers {
        println!("  {name}: {value}");
    }
    println!("body_len={}", report.body_len);
    if report.body_len > 0 {
        println!("body_preview={:?}", report.body_preview);
    }
    if let Some(count) = report.rendition_count {
        println!("renditions={count}");
    }
    Ok(())
}

/// Resolve the same episode several times through one playback identity, to
/// observe whether the vendor allows more than one model request per session.
fn resolve_repeated(
    video_id: &str,
    max_quality: u32,
    prefer_hevc: bool,
    times: u32,
) -> Result<(), String> {
    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(None));
    let session = PlaybackDeviceSession::new(store, device_base());
    let endpoints = Endpoints::from_base(&model_base());
    let resolver = PlaybackResolver::with_endpoints(&session, &client, endpoints);
    let profile = DeviceCodecProfile {
        supports_hevc: prefer_hevc,
        max_height: 1080,
    };
    for round in 1..=times {
        match block_on(resolver.resolve(
            &RequestScope::foreground(),
            video_id,
            profile,
            max_quality as i32,
            false,
        )) {
            Ok(ladder) => println!(
                "{round}: OK route={} renditions={}",
                ladder.route_used,
                ladder.renditions.len()
            ),
            Err(error) => println!("{round}: ERR {error}"),
        }
    }
    Ok(())
}

// ------------------------------------------------------- commentapi probes

#[derive(Clone, Copy)]
enum CommentProbe {
    /// Timed danmaku (`TimedComments`, comment_source 601).
    Danmaku,
    /// App comment page (`AppCommentPages`, comment_source 4).
    App,
}

/// Host the anonymous commentapi reads answer on (`CommentTransport.kt`).
const COMMENTAPI_HOST: &str = "https://api5-normal-sinfonlineb.fqnovel.com";

/// The POST body of one commentapi read (`TimedComments.read` /
/// `AppCommentPages.read` payloads, ported verbatim).
fn commentapi_body(
    probe: CommentProbe,
    series_id: &str,
    episode_id: &str,
    start_ms: u64,
    duration_ms: u64,
) -> String {
    match probe {
        CommentProbe::Danmaku => serde_json::json!({
            "comment_source": 601, "server_channel": 1000, "group_id": episode_id,
            "group_type": 30, "comment_type": 20, "sort": 1, "count": 90,
            "cursor": "", "aid": 8662, "compliance_status": 0,
            "business_param": {
                "book_id": series_id, "start_offset_time": start_ms,
                "playlet_item_duration": duration_ms,
                "need_danmaku_guide_type": [1, 3, 4, 2]
            }
        })
        .to_string(),
        CommentProbe::App => serde_json::json!({
            "comment_source": 4, "server_channel": 18, "group_id": episode_id,
            "group_type": 30, "comment_type": 4, "sort": 1, "need_count": true,
            "count": 20, "cursor": "", "aid": 8662, "compliance_status": 0,
            "business_param": {"book_id": series_id, "req_type": 0}
        })
        .to_string(),
    }
}

/// Device query every commentapi read carries (`CommentTransport.read`), in
/// Kotlin's `query.toSortedMap()` order.
fn commentapi_query(device_id: &str, iid: &str, now_ms: i64) -> Vec<(String, String)> {
    [
        ("_rticket", now_ms.to_string()),
        ("ac", "wifi".into()),
        ("aid", "8662".into()),
        ("app_name", "novelread".into()),
        ("channel", "update_64".into()),
        ("device_brand", "Redmi".into()),
        ("device_id", device_id.to_string()),
        ("device_platform", "android".into()),
        ("device_type", "25053RT47C".into()),
        ("dpi", "520".into()),
        ("iid", iid.to_string()),
        ("language", "zh".into()),
        ("manifest_version_code", "73532".into()),
        ("os", "android".into()),
        ("os_api", "36".into()),
        ("os_version", "16".into()),
        ("resolution", "1280*2772".into()),
        ("ssmix", "a".into()),
        ("update_version_code", "73532".into()),
        ("version_code", "73532".into()),
        ("version_name", "7.3.5.32".into()),
    ]
    .into_iter()
    .map(|(key, value)| (key.to_string(), value))
    .collect()
}

/// The `Comment-Source` / `Server-Channel` header pair of one probe.
fn probe_source_channel(probe: CommentProbe) -> (&'static str, &'static str) {
    match probe {
        CommentProbe::Danmaku => ("601", "1000"),
        CommentProbe::App => ("4", "18"),
    }
}

fn print_probe(label: &str, result: &Result<redfruit_engine::scope::Fetch, String>, raw: bool) {
    match result {
        Ok(fetch) => {
            println!(
                "=== {label} -> HTTP {} len={} ===",
                fetch.status,
                fetch.text.len()
            );
            if raw {
                println!("{}", fetch.text);
            } else if !fetch.text.is_empty() {
                let preview: String = fetch.text.chars().take(1200).collect();
                println!("{preview}");
            }
            println!();
        }
        Err(error) => println!("=== {label} ERROR: {error} ===\n"),
    }
}

/// Probe the live commentapi read for one episode and print what came back, so
/// the live danmaku/comment contract can be recorded. Only this CLI touches
/// the upstream (no ad-hoc curl). Three transports are tried, mirroring
/// `CommentTransport.kt`: the anonymous `CommentSignature` variant, the same
/// with a registered guest identity, and the registered recommendation-signer
/// variant the Kotlin session transport uses.
fn probe_commentapi(
    series_id: &str,
    episode_id: &str,
    start_ms: u64,
    duration_ms: u64,
    raw: bool,
    probe: CommentProbe,
) -> Result<(), String> {
    use redfruit_engine::crypto::comment_signature::CommentSignature;

    let client = build_http_client(REQUEST_TIMEOUT_MS).map_err(|e| e.to_string())?;
    let mut device = BTreeMap::new();
    let mut cookie = String::new();
    if std::env::var("REDFRUIT_API_BASE").is_err() {
        let registered =
            block_on(register::register_new_with(&client)).map_err(|e| e.to_string())?;
        device.insert("device_id".into(), registered.registered.device_id.clone());
        device.insert("iid".into(), registered.registered.install_id.clone());
        device.insert("cdid".into(), registered.identity.cdid.clone());
        device.insert("openudid".into(), registered.identity.openudid.clone());
        cookie = registered
            .registered
            .cookies
            .iter()
            .filter(|(name, _)| {
                matches!(
                    name.as_str(),
                    "install_id" | "ttreq" | "store-region" | "store-region-src"
                )
            })
            .map(|(name, value)| format!("{name}={value}"))
            .collect::<Vec<_>>()
            .join("; ");
    }
    let device_id = device.get("device_id").map(String::as_str).unwrap_or("");
    let iid = device.get("iid").map(String::as_str).unwrap_or("");
    let now = cli_now_ms();
    let body = commentapi_body(probe, series_id, episode_id, start_ms, duration_ms);
    let (source, channel) = probe_source_channel(probe);
    let base = format!("{COMMENTAPI_HOST}/novel/commentapi/comment/list/{episode_id}/v1/");
    let scope = RequestScope::foreground();

    // A — anonymous transport: fixed placeholder device ids, CommentSignature
    // headers over the encoded query.
    {
        let pairs = commentapi_query("7397450988462912345", "7397450988462912346", now);
        let query = vendor::encode_query(&pairs);
        let nonce = {
            use rand::RngCore;
            let mut nonce = [0u8; 11];
            rand::thread_rng().fill_bytes(&mut nonce);
            nonce
        };
        let mut headers = vec![
            ("User-Agent".to_string(), vendor::VIDEO_UA.to_string()),
            ("Accept".to_string(), "application/json".to_string()),
            ("X-XS-From-Web".to_string(), "0".to_string()),
            ("Sdk-Version".to_string(), "2".to_string()),
            ("Comment-Source".to_string(), source.to_string()),
            ("Server-Channel".to_string(), channel.to_string()),
        ];
        headers.extend(CommentSignature.headers(&query, now, &nonce));
        let url = format!("{base}?{query}");
        let result = block_on(scope.sign_and_fetch_with(&client, &url, Some(&body), &headers))
            .map_err(|e| e.to_string());
        print_probe(&format!("anon+CommentSignature POST {base}"), &result, raw);
    }

    // B — registered guest identity, still CommentSignature-signed.
    if !device_id.is_empty() {
        let pairs = commentapi_query(device_id, iid, now);
        let query = vendor::encode_query(&pairs);
        let nonce = {
            use rand::RngCore;
            let mut nonce = [0u8; 11];
            rand::thread_rng().fill_bytes(&mut nonce);
            nonce
        };
        let mut headers = vec![
            ("User-Agent".to_string(), vendor::VIDEO_UA.to_string()),
            ("Accept".to_string(), "application/json".to_string()),
            ("X-XS-From-Web".to_string(), "0".to_string()),
            ("Sdk-Version".to_string(), "2".to_string()),
            ("Comment-Source".to_string(), source.to_string()),
            ("Server-Channel".to_string(), channel.to_string()),
        ];
        headers.extend(CommentSignature.headers(&query, now, &nonce));
        let url = format!("{base}?{query}");
        let result = block_on(scope.sign_and_fetch_with(&client, &url, Some(&body), &headers))
            .map_err(|e| e.to_string());
        print_probe(&format!("guest+CommentSignature POST {base}"), &result, raw);
    }

    // C — registered guest identity, the full recommendation-signer header set
    // at the registered app version, plus the registration cookie.
    if !device_id.is_empty() && !cookie.is_empty() {
        let mut pairs = vendor::catalog_params(&device, now);
        for (key, value) in pairs.iter_mut() {
            match key.as_str() {
                "version_code" | "manifest_version_code" | "update_version_code" | "pv_player" => {
                    *value = "74332".to_string()
                }
                "version_name" => *value = "7.4.3.32".to_string(),
                _ => {}
            }
        }
        let device_vec: Vec<(String, String)> =
            device.iter().map(|(k, v)| (k.clone(), v.clone())).collect();
        let signer = vendor::signer(&device_vec);
        let (url, mut headers) = vendor::signed_post(&signer, &base, &pairs, &body, &device_vec);
        headers.push(("Comment-Source".to_string(), source.to_string()));
        headers.push(("Server-Channel".to_string(), channel.to_string()));
        headers.push(("Cookie".to_string(), cookie.clone()));
        let result = block_on(scope.sign_and_fetch_with(&client, &url, Some(&body), &headers))
            .map_err(|e| e.to_string());
        print_probe(
            &format!("guest+recommendationSigner POST {base}"),
            &result,
            raw,
        );
    }
    Ok(())
}

fn block_on<F: std::future::Future>(future: F) -> F::Output {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("failed to start tokio runtime");
    runtime.block_on(future)
}
