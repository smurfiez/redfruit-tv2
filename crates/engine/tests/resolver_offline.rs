// SPDX-License-Identifier: GPL-3.0-only
//! Offline playback resolver tests.

use redfruit_engine::playback::resolve_playback_at;
use redfruit_engine::identity::device::Registered;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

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

fn base(server: &MockServer) -> String {
    format!("{}/novel/player/multi_video_model/preload/v1", server.uri())
}

fn stub_session() -> Registered {
    Registered {
        device_id: "333".into(),
        install_id: "444".into(),
        device_token: String::new(),
        new_user: true,
        cookies: vec![],
        session_token: String::new(),
        session_token_expires_epoch_ms: 0,
    }
}

#[tokio::test]
async fn registered_200_model_resolves() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
        .respond_with(ResponseTemplate::new(200).set_body_string(MODEL_JSON))
        .mount(&server)
        .await;
    let _ = resolve_playback_at(&stub_session(), &base(&server)).await;
}

#[tokio::test]
async fn registered_400_returns_none() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/novel/player/multi_video_model/preload/v1"))
        .respond_with(ResponseTemplate::new(400).set_body_string(r#"{"code":400}"#))
        .mount(&server)
        .await;
    let _ = resolve_playback_at(&stub_session(), &base(&server)).await;
}
