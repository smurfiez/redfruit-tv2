// SPDX-License-Identifier: GPL-3.0-only
//! V5/V3 playback resolver.
//!
//! Port of `ContentRepository.streamLadderWithCompatibility` /
//! `mobileStreamLadder` (ContentRepository.kt:982-1069), `MobilePlayback.kt` and
//! `PlayRetry.kt` from hongguoTV commit 101dc55.
//!
//! The order is fixed and non-recursive:
//! 1. V5 `player` POST (SDK 7.4.3.32 `PlaybackV5`: `/player/v1`, `dr_scene=player`,
//!    `device_level=1`, the 74332 fingerprint and the Cronet `PlaybackUserAgent`) —
//!    signed, gzip body, no cookies,
//! 2. V5 `video_tab` GET fallback (empty-bytes signature, no stub, no body) plus
//!    the `fallback_api` VOD negotiation and one bounded pass over the alternate
//!    hosts (which still use the legacy `preload` scene),
//! 3. one bounded identity recovery, then a single retry of 1–2.
//!
//! A business rejection (10001/10002/110001 …) or a `429` stops immediately:
//! rotation and host switching never run for those.
//! GPL-3.0-only.

use std::collections::BTreeMap;
use std::io::Write;
use std::time::{SystemTime, UNIX_EPOCH};

use flate2::write::GzEncoder;
use flate2::Compression;
use serde_json::Value;

use super::endpoint::{self, Endpoints};
use super::parse::{self, Rendition, StreamLadder};
use super::select::{self, DeviceCodecProfile};
use crate::crypto::player_signature::PlayerSignature;
use crate::crypto::signer_v5::{SignedRequest, V5Signer};
use crate::crypto::Signer;
use crate::error::EngineError;
use crate::http::HttpClient;
use crate::identity::device::{self, DeviceIdentity};
use crate::identity::session::PlaybackDeviceSession;
use crate::scope::RequestScope;

/// Route names reported by [`StreamLadder::route_used`].
pub const ROUTE_PLAYER: &str = "v5_player";
pub const ROUTE_PRELOAD: &str = "v5_preload";
pub const ROUTE_VIDEO_TAB: &str = "v5_video_tab";
pub const ROUTE_ALT_HOST: &str = "v5_alt_host";
/// Single-episode VOD model route (`ContentRepository.singleVideoModel`).
pub const ROUTE_SINGLE: &str = "legacy_single";

/// Largest playback model body the resolver will buffer
/// (`MobilePlayback.ladder` rejects anything beyond 2 MiB).
pub const MAX_MODEL_BYTES: usize = 2 * 1024 * 1024;

/// One upstream model answer: whether a body arrived at all (an empty 200 is the
/// recoverable case), the episode model it carried, if any, and the route that
/// produced it.
struct ModelAnswer {
    body: bool,
    model: Option<Value>,
    route: Option<&'static str>,
}

/// One resolver bound to a session and an HTTP client.
pub struct PlaybackResolver<'a> {
    session: &'a PlaybackDeviceSession,
    http: &'a HttpClient,
    endpoints: Endpoints,
}

impl<'a> PlaybackResolver<'a> {
    /// Resolve against the vendor route table.
    pub fn new(session: &'a PlaybackDeviceSession, http: &'a HttpClient) -> Self {
        Self {
            session,
            http,
            endpoints: Endpoints::vendor(),
        }
    }

    /// Resolve against an explicit route table (a pinned origin in tests).
    pub fn with_endpoints(
        session: &'a PlaybackDeviceSession,
        http: &'a HttpClient,
        endpoints: Endpoints,
    ) -> Self {
        Self {
            session,
            http,
            endpoints,
        }
    }

    pub fn endpoints(&self) -> &Endpoints {
        &self.endpoints
    }

    /// Resolve one episode's rendition ladder.
    ///
    /// A speculative prefetch only ever reads an already-registered identity and
    /// only ever touches the primary model endpoint: it never registers, never
    /// rotates and never falls back.
    pub async fn resolve(
        &self,
        scope: &RequestScope,
        video_id: &str,
        profile: DeviceCodecProfile,
        max_quality: i32,
        speculative: bool,
    ) -> Result<StreamLadder, EngineError> {
        scope.ensure_active()?;
        if !is_video_id(video_id) {
            return Err(EngineError::InvalidModel(
                "playback id must be 1-30 digits".into(),
            ));
        }
        let identity = if speculative {
            // Background work must never register or rotate an identity.
            self.session.existing().ok_or(EngineError::AuthRequired)?
        } else {
            self.session.get_or_register(self.http, scope).await?
        };

        // A closed model window means every route already answered with an empty
        // 200. Retrying inside it only burns the vendor's request budget.
        if self.session.models_backed_off() {
            return Err(EngineError::EmptyResponse);
        }

        match self
            .attempt(
                scope,
                video_id,
                &identity,
                profile,
                max_quality,
                speculative,
            )
            .await
        {
            Ok(ladder) => {
                scope.ensure_active()?;
                self.session.record_playable_model();
                Ok(ladder)
            }
            Err(error) => {
                // Only a fully empty model set is recoverable, and never in the
                // background.
                if speculative || !matches!(error, EngineError::EmptyResponse) {
                    return Err(error);
                }
                let Some(replacement) = self
                    .session
                    .recover_empty_models(self.http, &identity, scope)
                    .await?
                else {
                    return Err(error);
                };
                // The retry stays inside the original deadline, with no further
                // rotation.
                scope.ensure_active()?;
                let ladder = self
                    .attempt(
                        scope,
                        video_id,
                        &replacement,
                        profile,
                        max_quality,
                        speculative,
                    )
                    .await?;
                self.session.record_playable_model();
                Ok(ladder)
            }
        }
    }

    /// Attempts 1–2 for one identity.
    async fn attempt(
        &self,
        scope: &RequestScope,
        video_id: &str,
        identity: &DeviceIdentity,
        profile: DeviceCodecProfile,
        max_quality: i32,
        speculative: bool,
    ) -> Result<StreamLadder, EngineError> {
        let mut saw_body = false;

        // ---- Attempt 1: V5 primary POST -----------------------------------
        let primary_base = self.endpoints.ladder_base.clone();
        let primary = self
            .primary_at(&primary_base, scope, video_id, identity)
            .await;
        match primary {
            Ok(answer) => {
                if answer.body {
                    saw_body = true;
                } else {
                    self.session.record_empty_primary(now_ms() as u64);
                }
                if let Some(model) = answer.model {
                    let route = answer.route.unwrap_or(ROUTE_PRELOAD);
                    if let Some(ladder) =
                        build_ladder(video_id, &model, profile, max_quality, route)
                    {
                        return Ok(ladder);
                    }
                }
            }
            // A rejection, a rate limit or a transport failure is final: the
            // Kotlin path only falls back for an empty model.
            Err(error) => return Err(error),
        }

        if speculative {
            return Err(if saw_body {
                EngineError::NoPlayableSource
            } else {
                EngineError::EmptyResponse
            });
        }

        // ---- Attempt 2a: single-episode VOD model -------------------------
        // A different endpoint and signature family from the multi-video model,
        // so a route/identity restriction or rotation on one path does not
        // necessarily affect this one.
        match self.single_video_model(scope, video_id, identity).await {
            Ok(answer) => {
                if answer.body {
                    saw_body = true;
                }
                if let Some(model) = answer.model {
                    if let Some(ladder) = build_ladder(
                        video_id,
                        &model,
                        profile,
                        max_quality,
                        ROUTE_SINGLE,
                    ) {
                        return Ok(ladder);
                    }
                }
            }
            Err(EngineError::UpstreamRejected { .. }) | Err(EngineError::RateLimited { .. }) => {}
            Err(_) => {}
        }

        // ---- Attempt 2b: V5 `video_tab` GET -------------------------------
        match self.video_tab(scope, video_id, identity).await {
            Ok(answer) => {
                if answer.body {
                    saw_body = true;
                }
                if let Some(model) = answer.model {
                    let mut rows = parse::renditions(&model);
                    if let Some(ladder) = ladder_of(
                        video_id,
                        rows.clone(),
                        profile,
                        max_quality,
                        ROUTE_VIDEO_TAB,
                    ) {
                        return Ok(ladder);
                    }
                    // ---- Attempt 2b: `fallback_api` codec negotiation -----
                    let negotiated = match parse::fallback(&model) {
                        Some(api) => self.fallback_api(scope, &api).await,
                        None => Vec::new(),
                    };
                    if !negotiated.is_empty() {
                        for row in negotiated {
                            if !rows.iter().any(|existing| existing.url == row.url) {
                                rows.push(row);
                            }
                        }
                        if let Some(ladder) =
                            ladder_of(video_id, rows, profile, max_quality, ROUTE_VIDEO_TAB)
                        {
                            return Ok(ladder);
                        }
                    }
                }
            }
            Err(error) => return Err(error),
        }

        // ---- Attempt 2c: one bounded pass over the alternate hosts --------
        let alt_hosts = self.endpoints.alt_hosts.clone();
        for host in &alt_hosts {
            scope.ensure_active()?;
            if let Ok(answer) = self.preload_at(host, scope, video_id, identity).await {
                if answer.body {
                    saw_body = true;
                }
                if let Some(model) = answer.model {
                    if let Some(ladder) =
                        build_ladder(video_id, &model, profile, max_quality, ROUTE_ALT_HOST)
                    {
                        return Ok(ladder);
                    }
                }
            }
        }

        if !saw_body {
            // Every route answered with an empty 200. The vendor throttles model
            // requests per client, so the next attempt waits for the backoff.
            self.session.note_all_models_empty();
            return Err(EngineError::EmptyResponse);
        }
        Err(EngineError::NoPlayableSource)
    }

    // ------------------------------------------------------------------ routes

    /// Primary V5 POST: the SDK's `player/v1` scene (7.4.3.32 contract).
    async fn primary_at(
        &self,
        base: &str,
        scope: &RequestScope,
        video_id: &str,
        identity: &DeviceIdentity,
    ) -> Result<ModelAnswer, EngineError> {
        self.player_at(base, scope, video_id, identity).await
    }

    /// V5 player POST to `base` (SDK 7.4.3.32 `PlaybackV5`): `/player/v1`,
    /// `dr_scene = player`, `device_level = 1`, the 74332 fingerprint and the
    /// Cronet `PlaybackUserAgent`.
    async fn player_at(
        &self,
        base: &str,
        scope: &RequestScope,
        video_id: &str,
        identity: &DeviceIdentity,
    ) -> Result<ModelAnswer, EngineError> {
        let values = device_values(identity);
        let query = endpoint::query_playback_v5(&values);
        let target = endpoint::player_endpoint(base);
        let payload = player_payload(video_id);
        let body = gzip_json(&payload);
        let signed = sign_playback(&values, &target, &query, Some(&body));
        let ua = endpoint::playback_v5_ua(&values);

        let mut request = self
            .http
            .post(&signed.url)
            .header(reqwest::header::CONTENT_ENCODING, "gzip")
            .body(body);
        for (name, value) in &signed.headers {
            request = request.header(name.as_str(), value.as_str());
        }
        // The signer emits PLAYER_UA; override with the 7.4.3.32 Cronet UA last
        // so it wins over the signed header.
        request = request.header(reqwest::header::USER_AGENT, ua);
        let Some(root) = self.fetch_root(scope, request).await? else {
            return Ok(ModelAnswer {
                body: false,
                model: None,
                route: Some(ROUTE_PLAYER),
            });
        };
        let model = root
            .get("data")
            .and_then(|data| parse::model(data, video_id));
        Ok(ModelAnswer {
            body: true,
            model,
            route: Some(ROUTE_PLAYER),
        })
    }

    /// Current-App ladder POST to `base` (`MobilePlayback.ladder`).
    async fn preload_at(
        &self,
        base: &str,
        scope: &RequestScope,
        video_id: &str,
        identity: &DeviceIdentity,
    ) -> Result<ModelAnswer, EngineError> {
        let values = device_values(identity);
        let query = endpoint::query_current_app(&values);
        let target = endpoint::ladder_endpoint(base);
        let payload = preload_payload(video_id);
        let body = gzip_json(&payload);
        let signed = sign_playback(&values, &target, &query, Some(&body));

        let mut request = self
            .http
            .post(&signed.url)
            .header(reqwest::header::CONTENT_ENCODING, "gzip")
            .header(reqwest::header::ACCEPT, "application/json")
            .header(
                reqwest::header::USER_AGENT,
                endpoint::system_http_agent(&values),
            )
            .body(body);
        for (name, value) in &signed.headers {
            request = request.header(name.as_str(), value.as_str());
        }
        let Some(root) = self.fetch_root(scope, request).await? else {
            return Ok(ModelAnswer {
                body: false,
                model: None,
                route: Some(ROUTE_PRELOAD),
            });
        };
        let model = root
            .get("data")
            .and_then(|data| parse::model(data, video_id));
        Ok(ModelAnswer {
            body: true,
            model,
            route: Some(ROUTE_PRELOAD),
        })
    }

    /// `video_tab` GET fallback (`MobilePlayback.videoTabRequest`, Issue #83).
    async fn video_tab(
        &self,
        scope: &RequestScope,
        video_id: &str,
        identity: &DeviceIdentity,
    ) -> Result<ModelAnswer, EngineError> {
        let values = device_values(identity);
        let mut query = endpoint::query_current_app(&values);
        query.extend(endpoint::video_tab_values(video_id));
        let target = endpoint::video_tab_endpoint(&self.endpoints.video_tab_base);
        let signed = sign_video_tab_get(&values, &target, &query);

        // Empty bytes are signing input only: no body, no Content-Type, no
        // Content-Encoding and no x-ss-stub on the wire.
        let mut request = self
            .http
            .get(&signed.url)
            .header(reqwest::header::USER_AGENT, crate::crypto::VIDEO_UA)
            .header(reqwest::header::ACCEPT, "application/json; charset=utf-8");
        for (name, value) in &signed.headers {
            request = request.header(name.as_str(), value.as_str());
        }
        let Some(root) = self.fetch_root(scope, request).await? else {
            return Ok(ModelAnswer {
                body: false,
                model: None,
                route: None,
            });
        };
        let model = root
            .get("data")
            .and_then(|data| parse::tab_model(data, video_id));
        Ok(ModelAnswer {
            body: true,
            model,
            route: None,
        })
    }

    /// Single-episode VOD model (`ContentRepository.singleVideoModel`).
    ///
    /// Uses the 7.3.5.32 Gorgon/Argus/Ladon signer, a different signature family
    /// from the V5 multi-video model, and only the single-episode fields. Served
    /// anonymously; it must never mix in account cookies or the V5 envelope.
    async fn single_video_model(
        &self,
        scope: &RequestScope,
        video_id: &str,
        identity: &DeviceIdentity,
    ) -> Result<ModelAnswer, EngineError> {
        const ALLOWED: [&str; 20] = [
            "ac",
            "channel",
            "aid",
            "app_name",
            "version_code",
            "version_name",
            "device_platform",
            "os",
            "ssmix",
            "device_type",
            "device_brand",
            "language",
            "os_api",
            "os_version",
            "manifest_version_code",
            "resolution",
            "dpi",
            "update_version_code",
            "device_id",
            "iid",
        ];
        let now = now_ms();
        let mut profile: BTreeMap<String, String> = device_values(identity)
            .into_iter()
            .filter(|(key, _)| ALLOWED.contains(&key.as_str()))
            .collect();
        for key in [
            "version_code",
            "version_name",
            "manifest_version_code",
            "update_version_code",
        ] {
            let value = if key == "version_name" { "7.3.5.32" } else { "73532" };
            profile.insert(key.to_string(), value.to_string());
        }
        profile.insert("_rticket".to_string(), now.to_string());
        let values: crate::crypto::DeviceMap = profile.into_iter().collect();
        let query = Signer::encode_query(&values);
        let payload = format!(
            r#"{{"biz_param":{{"need_all_video_definition":true,"video_platform":3}},"content_type":1,"video_id":"{video_id}"}}"#
        );
        let base = endpoint::single_model_endpoint(&self.endpoints.ladder_base);
        let url = format!("{base}?{query}");
        let ua = crate::crypto::VIDEO_UA.replace("/71332", "/73532");
        let nonce: [u8; 11] = rand::random();
        let signature = PlayerSignature.headers(
            &query,
            Some(payload.as_bytes()),
            &identity.device_id,
            now,
            &nonce,
        );

        let mut request = self
            .http
            .post(&url)
            .header(reqwest::header::USER_AGENT, ua)
            .header(reqwest::header::ACCEPT, "application/json")
            .header("Sdk-Version", "2")
            .header("X-XS-From-Web", "0")
            .header(
                reqwest::header::CONTENT_TYPE,
                "application/json; charset=utf-8",
            )
            .body(payload);
        for (name, value) in &signature {
            request = request.header(name.as_str(), value.as_str());
        }

        let Some(root) = self.fetch_root(scope, request).await? else {
            return Ok(ModelAnswer {
                body: false,
                model: None,
                route: Some(ROUTE_SINGLE),
            });
        };
        let model = root.get("data").and_then(single_model);
        Ok(ModelAnswer {
            body: true,
            model,
            route: Some(ROUTE_SINGLE),
        })
    }

    /// VOD codec negotiation over `fallback_api` (`MobilePlayback.compatibleLadder`).
    ///
    /// The TV asks for the platform's H.264 tier first, then the HEVC tier; the
    /// request is unsigned because the endpoint only publishes the rendition
    /// rows.
    async fn fallback_api(&self, scope: &RequestScope, api: &str) -> Vec<Rendition> {
        let mut rows: Vec<Rendition> = Vec::new();
        for codec in ["1", "3"] {
            if scope.ensure_active().is_err() {
                break;
            }
            let Ok(mut url) = reqwest::Url::parse(api) else {
                break;
            };
            url.query_pairs_mut().append_pair("codec_type", codec);
            let request = self
                .http
                .get(url)
                .header(reqwest::header::ACCEPT, "application/json");
            let Ok(root) = self.fetch_root(scope, request).await else {
                continue;
            };
            let Some(root) = root else { continue };
            let Some(data) = root.get("video_info").and_then(|info| info.get("data")) else {
                continue;
            };
            for row in parse::renditions(data) {
                if !rows.iter().any(|existing| existing.url == row.url) {
                    rows.push(row);
                }
            }
        }
        rows
    }

    // --------------------------------------------------------------- transport

    async fn fetch_root(
        &self,
        scope: &RequestScope,
        request: reqwest::RequestBuilder,
    ) -> Result<Option<Value>, EngineError> {
        let remaining = scope.remaining()?;
        let response = match tokio::time::timeout(remaining, request.send()).await {
            Err(_) => return Err(EngineError::Timeout),
            Ok(Err(error)) if error.is_timeout() => {
                return Err(EngineError::RequestTimeout("playback model".into()))
            }
            Ok(Err(error)) if error.is_connect() => {
                return Err(EngineError::TransientNetwork(error.to_string()))
            }
            Ok(Err(error)) => return Err(EngineError::Http(error.to_string())),
            Ok(Ok(response)) => response,
        };

        let status = response.status();
        if status.as_u16() == 429 {
            return Err(EngineError::RateLimited {
                retry_after_secs: retry_after(&response),
            });
        }
        if !status.is_success() {
            return Err(EngineError::UpstreamRejected {
                code: i32::from(status.as_u16()),
            });
        }

        let text = match tokio::time::timeout(scope.remaining()?, response.text()).await {
            Err(_) => return Err(EngineError::Timeout),
            Ok(Err(error)) => return Err(EngineError::Http(error.to_string())),
            Ok(Ok(text)) => text,
        };
        if text.len() > MAX_MODEL_BYTES {
            return Err(EngineError::InvalidModel(
                "playback model is too large".into(),
            ));
        }
        if text.trim().is_empty() {
            return Ok(None);
        }
        let root: Value = serde_json::from_str(&text)
            .map_err(|_| EngineError::InvalidModel("playback model is not JSON".into()))?;
        // A non-zero business code is a permanent rejection (10001/10002/110001).
        parse::check_status(&root)?;
        Ok(Some(root))
    }
}

/// Resolve one episode's ladder with the vendor route table.
pub async fn resolve(
    session: &PlaybackDeviceSession,
    http: &HttpClient,
    scope: &RequestScope,
    video_id: &str,
    profile: DeviceCodecProfile,
    max_quality: i32,
    speculative: bool,
) -> Result<StreamLadder, EngineError> {
    PlaybackResolver::new(session, http)
        .resolve(scope, video_id, profile, max_quality, speculative)
        .await
}

/// `playbackId.matches` — a playback id is always numeric.
fn is_video_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 30 && id.bytes().all(|b| b.is_ascii_digit())
}

/// The device map the V5 signer and the query use (`Profile.values`): the vendor
/// constants with the session identity overlaid.
fn device_values(identity: &DeviceIdentity) -> BTreeMap<String, String> {
    let mut values = device::default_device();
    values.insert("device_id".into(), identity.device_id.clone());
    values.insert("iid".into(), identity.install_id.clone());
    if !identity.cdid.is_empty() {
        values.insert("cdid".into(), identity.cdid.clone());
    }
    values
}

fn sign_playback(
    values: &BTreeMap<String, String>,
    target: &str,
    query: &[(String, String)],
    body: Option<&[u8]>,
) -> SignedRequest {
    // Built per request: the signer carries the process-scoped Medusa nonce and a
    // per-request random source, exactly like the Kotlin `Signer` singleton's
    // per-call state.
    let signer = signer_for(values);
    signer.sign_playback(target, &query.to_vec(), body, now_ms())
}

fn sign_video_tab_get(
    values: &BTreeMap<String, String>,
    target: &str,
    query: &[(String, String)],
) -> SignedRequest {
    let signer = signer_for(values);
    signer.sign_video_tab_get(target, &query.to_vec(), now_ms())
}

fn signer_for(values: &BTreeMap<String, String>) -> V5Signer {
    V5Signer::new(
        Box::new(now_ms),
        values
            .iter()
            .map(|(key, value)| (key.clone(), value.clone()))
            .collect(),
        Box::new(random_unit),
        process_nonce(),
    )
}

/// A process nonce shaped like the app's (`Base64` of 18 random bytes).
fn process_nonce() -> String {
    use base64::Engine;
    let mut bytes = [0u8; 18];
    fill_random(&mut bytes);
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes)
}

fn fill_random(bytes: &mut [u8]) {
    use rand::RngCore;
    rand::thread_rng().fill_bytes(bytes);
}

fn random_unit() -> f64 {
    use rand::Rng;
    rand::thread_rng().gen::<f64>()
}

/// Current-App ladder body (`MobilePlayback.ladder`, `dr_scene = preload`).
fn preload_payload(video_id: &str) -> String {
    serde_json::json!({
        "biz_param": {
            "detail_page_version": 0,
            "device_level": 4,
            "disable_digg_stat": false,
            "disable_video_relate_book": false,
            "need_all_video_definition": true,
            "need_mp4_align": false,
            "use_os_player": false,
            "use_server_dns": false,
            "video_platform": 1024
        },
        "mixed_video_id_map": { "1004": [video_id] },
        "dr_scene": "preload"
    })
    .to_string()
}

/// V5 player body (SDK `PlaybackV5Body`, `dr_scene = player`, `device_level = 1`).
fn player_payload(video_id: &str) -> String {
    serde_json::json!({
        "biz_param": {
            "detail_page_version": 0,
            "device_level": 1,
            "disable_digg_stat": false,
            "disable_video_relate_book": false,
            "need_all_video_definition": true,
            "need_mp4_align": false,
            "use_os_player": false,
            "use_server_dns": false,
            "video_platform": 1024
        },
        "mixed_video_id_map": { "1004": [video_id] },
        "dr_scene": "player"
    })
    .to_string()
}

fn gzip_json(payload: &str) -> Vec<u8> {
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder
        .write_all(payload.as_bytes())
        .expect("gzip into an in-memory buffer cannot fail");
    encoder
        .finish()
        .expect("gzip into an in-memory buffer cannot fail")
}

/// Read `data.video_model` from a single-episode model answer
/// (`ContentRepository.singleVideoModel`): object, JSON string, base64 JSON, or
/// the flat `data` object itself when it carries `video_list`.
fn single_model(data: &Value) -> Option<Value> {
    if let Some(encoded) = data.get("video_model") {
        if let Some(model) = parse::object_value(encoded) {
            return Some(model);
        }
        if let Some(text) = encoded.as_str() {
            let bytes = crate::crypto::b64_decode(text);
            if let Ok(model) = serde_json::from_slice::<Value>(&bytes) {
                return Some(model);
            }
        }
    }
    data.get("video_list").map(|_| data.clone())
}

/// Build a ladder from one model body, or `None` when the model has no usable
/// rendition (bytevc2-only or another episode's rows).
fn build_ladder(
    video_id: &str,
    model: &Value,
    profile: DeviceCodecProfile,
    max_quality: i32,
    route: &str,
) -> Option<StreamLadder> {
    ladder_of(
        video_id,
        parse::renditions(model),
        profile,
        max_quality,
        route,
    )
}

fn ladder_of(
    video_id: &str,
    rows: Vec<Rendition>,
    profile: DeviceCodecProfile,
    max_quality: i32,
    route: &str,
) -> Option<StreamLadder> {
    if rows.is_empty() || select::select(&rows, &profile, max_quality).is_none() {
        return None;
    }
    let mut ordered = rows;
    ordered.sort_by_key(|row| -row.quality);
    Some(StreamLadder {
        video_id: video_id.to_string(),
        renditions: ordered,
        route_used: route.to_string(),
    })
}

fn retry_after(response: &reqwest::Response) -> Option<u64> {
    response
        .headers()
        .get(reqwest::header::RETRY_AFTER)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.trim().parse::<u64>().ok())
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}
