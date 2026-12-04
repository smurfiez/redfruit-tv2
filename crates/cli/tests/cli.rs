// SPDX-License-Identifier: GPL-3.0-only
//! Offline CLI tests: argument handling only, never the network.

use assert_cmd::Command;
use predicates::prelude::*;

fn cli() -> Command {
    Command::cargo_bin("hongguo-cli").expect("hongguo-cli binary")
}

#[test]
fn help_lists_subcommands() {
    cli()
        .arg("--help")
        .assert()
        .success()
        .stdout(predicate::str::contains("resolve"))
        .stdout(predicate::str::contains("home"))
        .stdout(predicate::str::contains("search"))
        .stdout(predicate::str::contains("detail"));

    cli()
        .assert()
        .success()
        .stdout(predicate::str::contains("COMMANDS"));
}

#[test]
fn non_numeric_video_id_exits_nonzero_without_network() {
    cli()
        .args(["resolve", "not-a-number"])
        .assert()
        .failure()
        .code(2)
        .stderr(predicate::str::contains("must be numeric"));

    cli()
        .args(["detail", "../etc/passwd"])
        .assert()
        .failure()
        .code(2)
        .stderr(predicate::str::contains("must be numeric"));
}

#[test]
fn unknown_command_exits_nonzero() {
    cli()
        .arg("frobnicate")
        .assert()
        .failure()
        .code(2)
        .stderr(predicate::str::contains("unknown command"));
}

#[test]
fn resolve_requires_a_video_id() {
    cli()
        .arg("resolve")
        .assert()
        .failure()
        .code(2)
        .stderr(predicate::str::contains("missing <VIDEO_ID>"));
}

// ---------------------------------------------------------------------------
// Fetch-and-parse coverage against a local mock upstream (no real network).
// ---------------------------------------------------------------------------

use wiremock::matchers::{header, method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// Point one command at the mock upstream without touching process globals.
fn pointed(server: &MockServer) -> Command {
    let uri = server.uri();
    let mut command = cli();
    command.env("REDFRUIT_API_BASE", &uri);
    command.env("REDFRUIT_MODEL_BASE", &uri);
    command.env("REDFRUIT_DEVICE_BASE", &uri);
    command
}

/// A `bookmall/tab/v1` body: the recommendation column (`tab_type 16`) wrapping
/// one card inside `cell_data[].cell_data[].video_data[]`.
const HOME_BODY: &str = r#"{"code":0,"data":{"tab_item":[{"tab_type":16,"session_id":"sess-abc",
  "cell_data":[{"cell_data":[{"video_data":[
    {"series_id":"1004","series_title":"Test Drama","series_cover":"https://cdn.test/c.jpg","episode_cnt":80}
  ]}]}]}]}}"#;
/// A `search/page/v1` body: the 短剧 tab (`tab_type 11`).
const SEARCH_BODY: &str = r#"{"code":0,"search_tabs":[{"tab_type":11,"data":[
  {"video_data":[{"series_id":"2002","series_title":"Search Drama","series_cover":"https://cdn.test/s.jpg"}]}
]}]}"#;
const DETAIL_BODY: &str = r#"{"id":"1004","title":"Detail Drama","status":"完结","total_episodes":2,"episodes":[{"id":"e1","number":1,"title":"One"},{"id":"e2","number":2,"title":"Two"}]}"#;

#[tokio::test]
async fn home_fetches_and_prints_cards() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/bookmall/tab/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(HOME_BODY))
        .mount(&server)
        .await;
    pointed(&server)
        .arg("home")
        .assert()
        .success()
        .stdout(predicate::str::contains("Test Drama"));
}

#[tokio::test]
async fn search_fetches_and_prints_cards() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/search/tab/v"))
        .respond_with(ResponseTemplate::new(200).set_body_string(SEARCH_BODY))
        .mount(&server)
        .await;
    pointed(&server)
        .args(["search", "drama"])
        .assert()
        .success()
        .stdout(predicate::str::contains("Search Drama"));
}

#[tokio::test]
async fn detail_fetches_episode_directory() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/bookapi/multi-detail/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(DETAIL_BODY))
        .mount(&server)
        .await;
    pointed(&server)
        .args(["detail", "1004"])
        .assert()
        .success()
        .stdout(predicate::str::contains("Detail Drama"))
        .stdout(predicate::str::contains("2 episodes"));
}

/// A current-App ladder body: the episode model lives under `data["1004"][id]`
/// so only the requested episode can ever be played.
const LADDER_BODY: &str = r#"{"code":0,"data":{"1004":{"1004":{"video_model":{"video_list":{
  "h265":{"codec_type":"h265","quality_desc":"1080P","main_url":"https://cdn.test/hevc.mp4"},
  "h264":{"codec_type":"h264","quality_desc":"720P","main_url":"https://cdn.test/avc.mp4"}
}}}}}}"#;

fn mount_ladder(server: &MockServer) -> impl std::future::Future<Output = ()> + '_ {
    // The batch preload primary answers with the same batch body; it parses
    // it too.
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
        .respond_with(ResponseTemplate::new(200).set_body_string(LADDER_BODY))
        .mount(server)
}

fn mount_register(server: &MockServer) -> impl std::future::Future<Output = ()> + '_ {
    Mock::given(method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"333","install_id":"444","device_token":"tok","new_user":1}"#,
        ))
        .mount(server)
}

#[tokio::test]
async fn resolve_no_hevc_skips_h265_rendition() {
    let server = MockServer::start().await;
    mount_register(&server).await;
    mount_ladder(&server).await;
    pointed(&server)
        .args(["resolve", "1004", "--no-hevc"])
        .assert()
        .success()
        .stdout(predicate::str::contains("avc.mp4"));
}

#[tokio::test]
async fn resolve_with_hevc_allowed_prefers_highest_quality() {
    let server = MockServer::start().await;
    mount_register(&server).await;
    mount_ladder(&server).await;
    pointed(&server)
        .args(["resolve", "1004"])
        .assert()
        .success()
        .stdout(predicate::str::contains("hevc.mp4"));
}

#[tokio::test]
async fn account_qr_prints_session_fields_without_cookies() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/passport/web/get_qrcode/"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(
                    r#"{"data":{"token":"qr-token-123","qrcode_index_url":"https://passport.test/scan","expires_in":120}}"#,
                )
                .append_header(
                    "set-cookie",
                    "passport_csrf_token=super-secret-cookie; Path=/; HttpOnly",
                ),
        )
        .mount(&server)
        .await;

    pointed(&server)
        .env("REDFRUIT_PASSPORT_BASE", server.uri())
        .args(["account", "qr", "--json"])
        .assert()
        .success()
        .stdout(predicate::str::contains("qr-token-123"))
        .stdout(predicate::str::contains("https://passport.test/scan"))
        .stdout(predicate::str::contains("expires_at_ms"))
        .stdout(predicate::str::contains("super-secret-cookie").not())
        .stdout(predicate::str::contains("passport_csrf_token").not());
}

#[tokio::test]
async fn account_profile_uses_cloud_get_signing_and_never_prints_the_cookie() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/reading/user/info/v1/"))
        .and(query_param("version_code", "72232"))
        .and(query_param("version_name", "7.2.2.32"))
        .and(header("cookie", "sessionid=super-secret-cookie"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"user_id":"u1","biz_user_id":"b7","name":"Viewer","avatar_url":"avatar.jpg"}"#,
        ))
        .mount(&server)
        .await;

    pointed(&server)
        .args([
            "account",
            "profile",
            "--cookie",
            "sessionid=super-secret-cookie",
        ])
        .assert()
        .success()
        .stdout(predicate::str::contains("user_id: u1"))
        .stdout(predicate::str::contains("name: Viewer"))
        .stdout(predicate::str::contains("avatar_url: avatar.jpg"))
        .stdout(predicate::str::contains("super-secret-cookie").not())
        .stdout(predicate::str::contains("sessionid=").not());
}
