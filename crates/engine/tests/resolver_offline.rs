// SPDX-License-Identifier: GPL-3.0-only
// Task 5 verification: V5 playback resolver (wiremock, offline).

use redfruit_engine::identity::{PlaybackDeviceSession, Registered};
use redfruit_engine::playback::resolve_playback_at;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn session() -> PlaybackDeviceSession {
    PlaybackDeviceSession::new(|| async {
        Ok(Registered {
            device_id: "333".into(),
            install_id: "444".into(),
            device_token: String::new(),
            new_user: true,
            cookies: vec![],
        })
    })
}

const MODEL_JSON: &str = r#"{
  "code": 0,
  "data": {
    "1004": {
      "ep01": {
        "video_model": {
          "video_list": {
            "a": { "codec_type": "h264", "main_url": "https://cdn.test/ep01_1080.mp4", "quality_desc": "1080P" }
          }
        }
      }
    }
  }
}"#;

#[tokio::test]
async fn registered_200_model_resolves() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
        .respond_with(ResponseTemplate::new(200).set_body_string(MODEL_JSON))
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let base = format!("{}/novel/player/multi_video_model/preload/v1", server.uri());
    let info = resolve_playback_at(&client, &session(), &base, "ep01", 1080, 1_800_000_000_000)
        .await
        .unwrap();
    assert_eq!("https://cdn.test/ep01_1080.mp4", info.url);
    assert_eq!("1080P", info.quality);
}

#[tokio::test]
async fn upstream_code_101000_is_rejected() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"code":101000}"#))
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let base = format!("{}/novel/player/multi_video_model/preload/v1", server.uri());
    let e = resolve_playback_at(&client, &session(), &base, "ep01", 1080, 1_800_000_000_000)
        .await
        .unwrap_err();
    assert!(matches!(e, redfruit_engine::error::EngineError::UpstreamRejected { code: 101000 }));
}

#[tokio::test]
async fn empty_200_is_empty_response() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(200).set_body_string(""))
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let base = format!("{}/novel/player/multi_video_model/preload/v1", server.uri());
    let e = resolve_playback_at(&client, &session(), &base, "ep01", 1080, 1_800_000_000_000)
        .await
        .unwrap_err();
    assert!(matches!(e, redfruit_engine::error::EngineError::EmptyResponse));
}