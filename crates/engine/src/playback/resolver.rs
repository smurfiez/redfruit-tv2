// SPDX-License-Identifier: GPL-3.0-only
//! V5/V3 playback resolver.
//!
//! Port of `ContentRepository.streamLadderWithCompatibility` /
//! `mobileStreamLadder` (ContentRepository.kt:982-1069), `MobilePlayback.kt` and
//! `PlayRetry.kt` from hongguoTV commit 101dc55.
//!
//! The order is fixed and non-recursive:
//! 1. V5-signed single-episode model POST (7.4.7.32 current-App contract:
//!    `/video_model/v1/`, the flat gzip JSON payload, `query_current_app` and
//!    the `system_http_agent` UA, signed with the Medusa V5 envelope
//!    `field 21 = 369` + zero flags),
//! 2. the 7.4.3.32 V5 `player` POST fallback (`/player/v1`, `dr_scene=player`,
//!    `device_level=1`, the 74332 fingerprint and the Cronet
//!    `PlaybackUserAgent`) — signed, gzip body, no cookies,
//! 3. the single-episode VOD model (different signature family), then the V5
//!    `video_tab` GET fallback (empty-bytes signature, no stub, no body) plus
//!    the `fallback_api` VOD negotiation and one bounded pass over the
//!    alternate hosts (which first probe the same 7.4.7.32
//!    `/video_model/v1/` contract, then the legacy `preload` scene),
//! 4. one bounded identity recovery, then a single retry of 1–2.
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
pub const ROUTE_V5_SINGLE: &str = "v5_single";
pub const ROUTE_PLAYER: &str = "v5_player";
pub const ROUTE_PRELOAD: &str = "v5_preload";
pub const ROUTE_VIDEO_TAB: &str = "v5_video_tab";
pub const ROUTE_ALT_HOST: &str = "v5_alt_host";
/// 7.4.7.32 single-episode contract probed during the alternate-host sweep.
pub const ROUTE_V5_ALT_SINGLE: &str = "v5_alt_single";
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

    /// Probe only the single-episode VOD model route (`legacy_single`) once.
    pub async fn probe_single(
        &self,
        scope: &RequestScope,
        video_id: &str,
        profile: DeviceCodecProfile,
        max_quality: i32,
    ) -> Result<StreamLadder, EngineError> {
        scope.ensure_active()?;
        if !is_video_id(video_id) {
            return Err(EngineError::InvalidModel(
                "playback id must be 1-30 digits".into(),
            ));
        }
        let identity = self.session.get_or_register(self.http, scope).await?;
        let answer = self.single_video_model(scope, video_id, &identity).await?;
        if !answer.body {
            return Err(EngineError::EmptyResponse);
        }
        let Some(model) = answer.model else {
            return Err(EngineError::NoPlayableSource);
        };
        build_ladder(video_id, &model, profile, max_quality, ROUTE_SINGLE)
            .ok_or(EngineError::NoPlayableSource)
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
                    self.session.note_all_models_empty();
                    return Err(error);
                };
                // The post-rotation retry runs primary only (no fallback sweep)
                // inside the original deadline, with no further rotation.
                scope.ensure_active()?;
                match self
                    .try_primary(scope, video_id, &replacement, profile, max_quality)
                    .await?
                {
                    Ok(ladder) => {
                        scope.ensure_active()?;
                        self.session.record_playable_model();
                        Ok(ladder)
                    }
                    Err(true) => Err(EngineError::NoPlayableSource),
                    Err(false) => {
                        self.session.note_all_models_empty();
                        Err(EngineError::EmptyResponse)
                    }
                }
            }
        }
    }

    /// Resolve one batch-preload wave: ONE signed multi-id model POST covering
    /// every requested episode (the official client's primary route accepts a
    /// tier → list of ids, so a wave costs one model request instead of one
    /// per episode).
    ///
    /// Dedupes ids preserving order; an empty slice returns an empty map
    /// without touching the network. Ids the vendor answered nothing usable
    /// for map to `None`. The session backoff / empty-primary bookkeeping is
    /// deliberately not touched — batch is opportunistic prewarm; terminal
    /// vendor errors (10001 / 429 / UpstreamRejected) surface as `Err` and the
    /// caller decides what to do.
    pub async fn resolve_batch(
        &self,
        scope: &RequestScope,
        video_ids: &[String],
        identity: &DeviceIdentity,
        profile: DeviceCodecProfile,
        max_quality: i32,
    ) -> Result<BTreeMap<String, Option<StreamLadder>>, EngineError> {
        scope.ensure_active()?;
        let mut unique: Vec<&str> = Vec::new();
        for id in video_ids {
            if !is_video_id(id) {
                return Err(EngineError::InvalidModel(
                    "playback id must be 1-30 digits".into(),
                ));
            }
            if !unique.contains(&id.as_str()) {
                unique.push(id.as_str());
            }
        }
        let mut ladders: BTreeMap<String, Option<StreamLadder>> = BTreeMap::new();
        if unique.is_empty() {
            return Ok(ladders);
        }
        let Some(root) = self
            .preload_post(&self.endpoints.ladder_base, scope, &unique, identity)
            .await?
        else {
            // An empty 200 is not a failure for a prewarm wave: no id has a
            // model, and no bookkeeping is updated.
            for id in unique {
                ladders.insert(id.to_string(), None);
            }
            return Ok(ladders);
        };
        let data = root.get("data");
        for id in unique {
            let ladder = data
                .and_then(|data| parse::model(data, id))
                .and_then(|model| build_ladder(id, &model, profile, max_quality, ROUTE_PRELOAD));
            ladders.insert(id.to_string(), ladder);
        }
        Ok(ladders)
    }

    /// Run the batch preload route (the official client's primary) once and
    /// try to build a ladder.
    ///
    /// Returns `Ok(Ok(ladder))` on success, `Ok(Err(saw_body))` when the route
    /// did not yield a playable ladder (recording an empty primary when
    /// `!saw_body`), or `Err(error)` on terminal errors.
    async fn try_primary(
        &self,
        scope: &RequestScope,
        video_id: &str,
        identity: &DeviceIdentity,
        profile: DeviceCodecProfile,
        max_quality: i32,
    ) -> Result<Result<StreamLadder, bool>, EngineError> {
        let primary_base = self.endpoints.ladder_base.clone();
        // Primary = the batch preload route, mirroring the official 7.4.7.32
        // client (captured 2026-12-04): `mixed_video_id_map` body, batch
        // response keyed per id.
        let answer = self
            .preload_at(&primary_base, scope, video_id, identity)
            .await?;
        if !answer.body {
            self.session.record_empty_primary(now_ms() as u64);
        }
        if let Some(model) = answer.model {
            let route = answer.route.unwrap_or(ROUTE_PRELOAD);
            if let Some(ladder) = build_ladder(video_id, &model, profile, max_quality, route) {
                return Ok(Ok(ladder));
            }
        }
        Ok(Err(answer.body))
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
        // ---- Attempt 1: V5 primary POST -----------------------------------
        let mut saw_body = match self
            .try_primary(scope, video_id, identity, profile, max_quality)
            .await?
        {
            Ok(ladder) => return Ok(ladder),
            Err(body) => body,
        };

        if speculative {
            return Err(if saw_body {
                EngineError::NoPlayableSource
            } else {
                EngineError::EmptyResponse
            });
        }

        // ---- Attempt 1b: single-episode V5 POST ----------------------------
        // The live-verified 7.4.7.32 `video_model/v1/` route, demoted behind
        // the batch preload primary (the official client's order). Its errors
        // stay terminal, like the primary's and the `player`'s.
        let answer = self
            .v5_video_model_at(
                &self.endpoints.ladder_base,
                scope,
                video_id,
                identity,
                ROUTE_V5_SINGLE,
            )
            .await?;
        if answer.body {
            saw_body = true;
        }
        if let Some(model) = answer.model {
            if let Some(ladder) = build_ladder(
                video_id,
                &model,
                profile,
                max_quality,
                answer.route.unwrap_or(ROUTE_V5_SINGLE),
            ) {
                return Ok(ladder);
            }
        }

        // ---- Attempt 1c: legacy V5 player POST ----------------------------
        // The 7.4.3.32 `player` scene stays in the ladder as the fallback for
        // the single-episode primary while the signer/route A/B runs live.
        // Its errors stay terminal, like the primary's and the `video_tab`'s.
        let answer = self
            .player_at(&self.endpoints.ladder_base, scope, video_id, identity)
            .await?;
        if answer.body {
            saw_body = true;
        }
        if let Some(model) = answer.model {
            if let Some(ladder) =
                build_ladder(video_id, &model, profile, max_quality, ROUTE_PLAYER)
            {
                return Ok(ladder);
            }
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

        // If every route so far answered with an empty body, do not burn the
        // burst budget sweeping alternate hosts.
        if !saw_body {
            return Err(EngineError::EmptyResponse);
        }

        // ---- Attempt 2c: one bounded pass over the alternate hosts --------
        let alt_hosts = self.endpoints.alt_hosts.clone();
        for host in &alt_hosts {
            scope.ensure_active()?;
            // The 7.4.7.32 single-episode contract also exists on the
            // alternate hosts; it reports under its own label there
            // (`ROUTE_V5_ALT_SINGLE`).
            if let Ok(answer) = self
                .v5_video_model_at(host, scope, video_id, identity, ROUTE_V5_ALT_SINGLE)
                .await
            {
                if let Some(model) = answer.model {
                    if let Some(ladder) =
                        build_ladder(video_id, &model, profile, max_quality, ROUTE_V5_ALT_SINGLE)
                    {
                        return Ok(ladder);
                    }
                }
            }
            if let Ok(answer) = self.preload_at(host, scope, video_id, identity).await {
                if let Some(model) = answer.model {
                    if let Some(ladder) =
                        build_ladder(video_id, &model, profile, max_quality, ROUTE_ALT_HOST)
                    {
                        return Ok(ladder);
                    }
                }
            }
        }

        Err(EngineError::NoPlayableSource)
    }

    // ------------------------------------------------------------------ routes

    /// V5-signed single-episode model POST to `base`
    /// (`/novel/player/video_model/v1/`, the 7.4.7.32 current-App contract):
    /// `query_current_app` (74732), the flat gzip JSON payload, the
    /// `system_http_agent` UA and the Medusa V5 envelope (`field 21 = 369`,
    /// zero flags). The route tag is `ROUTE_V5_SINGLE` on the primary base and
    /// `ROUTE_V5_ALT_SINGLE` when the alternate-host sweep probes it.
    async fn v5_video_model_at(
        &self,
        base: &str,
        scope: &RequestScope,
        video_id: &str,
        identity: &DeviceIdentity,
        route: &'static str,
    ) -> Result<ModelAnswer, EngineError> {
        let values = device_values(identity);
        let query = endpoint::query_current_app(&values);
        let target = endpoint::v5_single_model_endpoint(base);
        let payload = v5_single_payload(video_id);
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
                route: Some(route),
            });
        };
        // `data.video_model` may be an object or a JSON string, and the
        // endpoint also answers with the batch layout — both parse here.
        let model = root
            .get("data")
            .and_then(|data| parse::model(data, video_id))
            .or_else(|| root.get("data").and_then(single_model));
        Ok(ModelAnswer {
            body: true,
            model,
            route: Some(route),
        })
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
        match self.preload_post(base, scope, &[video_id], identity).await? {
            None => Ok(ModelAnswer {
                body: false,
                model: None,
                route: Some(ROUTE_PRELOAD),
            }),
            Some(root) => Ok(ModelAnswer {
                body: true,
                model: root.get("data").and_then(|data| parse::model(data, video_id)),
                route: Some(ROUTE_PRELOAD),
            }),
        }
    }

    /// V5-signed batch-preload POST to `base`: the current-App ladder contract
    /// (7.4.7.32, same headers/query/signing as the single-episode primary) with
    /// the `mixed_video_id_map` body carrying one tier → list of episode ids.
    /// Returns the decoded root, or `None` when the vendor answered no body.
    async fn preload_post(
        &self,
        base: &str,
        scope: &RequestScope,
        ids: &[&str],
        identity: &DeviceIdentity,
    ) -> Result<Option<Value>, EngineError> {
        let values = device_values(identity);
        let query = endpoint::query_current_app(&values);
        let target = endpoint::ladder_endpoint(base);
        let payload = preload_payload_multi(ids);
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
        self.fetch_root(scope, request).await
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
    // ByteDance API Gateway (`tt_agw`) shadow-drops playback-model requests
    // whose Medusa V5 `field 21` is `312` (`HTTP 200` + `content-length: 0`),
    // so production signs with the Task-1 envelope: `field 21 = 369` (zigzag
    // `738`) and the 8 zero-byte flags. The pre-PR #122 `new_legacy` signer
    // stays reachable through the `probe-diag` A/B (`legacy-signer` variant).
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
/// Batch preload body — the official 7.4.7.32 client's primary model fetch
/// (captured 2026-12-04, `docs/plan/10-TIER1-CAPTURE-JOURNAL.md` §22):
/// `mixed_video_id_map` keyed by quality tier, `device_level` 2,
/// `use_server_dns` true with the `cold_start_stage` scene. `ids` accepts
/// several episodes in one request; the wire dedupes and keeps order.
fn preload_payload_multi(ids: &[&str]) -> String {
    let mut unique: Vec<&str> = Vec::new();
    for id in ids {
        if !unique.contains(id) {
            unique.push(id);
        }
    }
    serde_json::json!({
        "biz_param": {
            "detail_page_version": 0,
            "device_level": 2,
            "disable_digg_stat": false,
            "disable_video_relate_book": false,
            "need_all_video_definition": true,
            "need_mp4_align": false,
            "use_os_player": false,
            "use_server_dns": true,
            "use_server_dns_scene": "cold_start_stage",
            "video_platform": 1024
        },
        "mixed_video_id_map": { "1004": unique },
        "dr_scene": "preload"
    })
    .to_string()
}

/// V5 single-episode model body: a flat JSON object — no `biz_param` wrapper,
/// no `dr_scene` (7.4.7.32 `video_model/v1/` contract).
fn v5_single_payload(video_id: &str) -> String {
    serde_json::json!({
        "video_id": video_id,
        "video_id_type": 0,
        "device_level": 4,
        "need_all_video_definition": true,
        "need_mp4_align": false,
        "use_os_player": false,
        "video_platform": 1024,
        "source": 4,
        "from_video_id": ""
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

/// Purely additive wire diagnostics used by `redfruit-cli probe-diag`.
pub mod diag {
    use super::*;
    use std::time::Duration;

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum DiagVariant {
        Baseline,
        Cookies,
        DeviceToken,
        Http1,
        LegacySigner,
        V5Single,
        Reg74332,
        AltDevice,
        HostSinfonlinea,
        Preload,
        VideoTab,
        Single,
    }

    impl DiagVariant {
        pub fn parse(raw: &str) -> Result<Self, String> {
            match raw {
                "baseline" => Ok(Self::Baseline),
                "cookies" => Ok(Self::Cookies),
                "device-token" => Ok(Self::DeviceToken),
                "http1" => Ok(Self::Http1),
                "legacy-signer" => Ok(Self::LegacySigner),
                "v5-single" => Ok(Self::V5Single),
                "reg-74332" => Ok(Self::Reg74332),
                "alt-device" => Ok(Self::AltDevice),
                "host-sinfonlinea" => Ok(Self::HostSinfonlinea),
                "preload" => Ok(Self::Preload),
                "video-tab" => Ok(Self::VideoTab),
                "single" => Ok(Self::Single),
                other => Err(format!("unknown diagnostic variant: {other}")),
            }
        }

        pub fn as_str(self) -> &'static str {
            match self {
                Self::Baseline => "baseline",
                Self::Cookies => "cookies",
                Self::DeviceToken => "device-token",
                Self::Http1 => "http1",
                Self::LegacySigner => "legacy-signer",
                Self::V5Single => "v5-single",
                Self::Reg74332 => "reg-74332",
                Self::AltDevice => "alt-device",
                Self::HostSinfonlinea => "host-sinfonlinea",
                Self::Preload => "preload",
                Self::VideoTab => "video-tab",
                Self::Single => "single",
            }
        }
    }

    #[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
    pub struct DiagIdentity {
        pub device_id: String,
        pub install_id: String,
        pub cdid: String,
        pub openudid: String,
        pub device_token: String,
        pub session_token: String,
        pub cookies: Vec<(String, String)>,
        #[serde(default)]
        pub device_overrides: BTreeMap<String, String>,
    }

    #[derive(Clone, Debug)]
    pub struct DiagReport {
        pub variant: String,
        pub method: String,
        pub target: String,
        pub http_version: String,
        pub status: u16,
        pub headers: Vec<(String, String)>,
        pub body_len: usize,
        pub body_preview: String,
        pub rendition_count: Option<usize>,
        pub cookie_names_sent: Vec<String>,
        pub extra_headers_sent: Vec<String>,
    }

    pub async fn register_diag_identity(
        register_url: &str,
        variant: DiagVariant,
    ) -> Result<DiagIdentity, EngineError> {
        let client = crate::http::build_http_client(crate::http::REQUEST_TIMEOUT_MS)?;
        let mut overrides: BTreeMap<String, String> = BTreeMap::new();
        match variant {
            DiagVariant::Reg74332 => {
                overrides.insert("reg_version_code".into(), "74332".into());
                overrides.insert("reg_version_name".into(), "7.4.3.32".into());
                overrides.insert(
                    "user_agent".into(),
                    "com.phoenix.read/74332 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)"
                        .into(),
                );
            }
            DiagVariant::AltDevice => {
                overrides.insert("device_type".into(), "Pixel 8".into());
                overrides.insert("device_brand".into(), "Google".into());
                overrides.insert("device_manufacturer".into(), "Google".into());
                overrides.insert("os_version".into(), "14".into());
                overrides.insert("os_api".into(), "34".into());
                overrides.insert("build".into(), "AP2A.240805.005".into());
                overrides.insert("resolution".into(), "1080*2400".into());
                overrides.insert("dpi".into(), "420".into());
                overrides.insert("reg_version_code".into(), "74332".into());
                overrides.insert("reg_version_name".into(), "7.4.3.32".into());
                overrides.insert(
                    "user_agent".into(),
                    "com.phoenix.read/74332 (Linux; U; Android 14; zh_CN; Pixel 8; Build/AP2A.240805.005)"
                        .into(),
                );
            }
            _ => {}
        }

        let mut dev = device::default_device();
        for (k, v) in &overrides {
            dev.insert(k.clone(), v.clone());
        }
        let mut rnd = [0u8; 32];
        fill_random(&mut rnd);
        let reg = crate::identity::register::register_identity_at(
            &client,
            register_url,
            &dev,
            now_ms(),
            &rnd,
        )
        .await?;

        Ok(DiagIdentity {
            device_id: reg.identity.device_id,
            install_id: reg.identity.install_id,
            cdid: reg.identity.cdid,
            openudid: reg.identity.openudid,
            device_token: reg.registered.device_token,
            session_token: reg.registered.session_token,
            cookies: reg.registered.cookies,
            device_overrides: overrides,
        })
    }

    pub async fn probe_diag(
        base: &str,
        video_id: &str,
        variant: DiagVariant,
        diag_id: &DiagIdentity,
        cookie_override: Option<&str>,
        extra_ids: &[String],
    ) -> Result<DiagReport, EngineError> {
        let client = if variant == DiagVariant::Http1 {
            reqwest::Client::builder()
                .timeout(Duration::from_millis(crate::http::REQUEST_TIMEOUT_MS))
                .redirect(reqwest::redirect::Policy::none())
                .http1_only()
                .build()
                .map_err(|e| EngineError::BuildClient(e.to_string()))?
        } else {
            crate::http::build_http_client(crate::http::REQUEST_TIMEOUT_MS)?
        };

        let mut values = device::default_device();
        for (k, v) in &diag_id.device_overrides {
            values.insert(k.clone(), v.clone());
        }
        values.insert("device_id".into(), diag_id.device_id.clone());
        values.insert("iid".into(), diag_id.install_id.clone());
        if !diag_id.cdid.is_empty() {
            values.insert("cdid".into(), diag_id.cdid.clone());
        }

        let mut cookie_names_sent = Vec::new();
        let mut extra_headers_sent = Vec::new();

        let (method, target, mut request) = match variant {
            DiagVariant::Preload => {
                let query = endpoint::query_current_app(&values);
                let target = endpoint::ladder_endpoint(base);
                let payload = preload_payload_multi(
                    &std::iter::once(video_id)
                        .chain(extra_ids.iter().map(String::as_str))
                        .collect::<Vec<_>>(),
                );
                let body = gzip_json(&payload);
                let signed = sign_playback(&values, &target, &query, Some(&body));
                let mut req = client
                    .post(&signed.url)
                    .header(reqwest::header::CONTENT_ENCODING, "gzip")
                    .header(reqwest::header::ACCEPT, "application/json")
                    .header(
                        reqwest::header::USER_AGENT,
                        endpoint::system_http_agent(&values),
                    )
                    .body(body);
                for (name, value) in &signed.headers {
                    req = req.header(name.as_str(), value.as_str());
                }
                ("POST", target, req)
            }
            DiagVariant::V5Single => {
                // The production path in one request: `V5Signer::new`
                // (`field 21 = 369`, zero flags) signing the 7.4.7.32
                // single-episode model POST (`sign_playback` builds the
                // production signer).
                let query = endpoint::query_current_app(&values);
                let target = endpoint::v5_single_model_endpoint(base);
                let payload = v5_single_payload(video_id);
                let body = gzip_json(&payload);
                let signed = sign_playback(&values, &target, &query, Some(&body));
                let mut req = client
                    .post(&signed.url)
                    .header(reqwest::header::CONTENT_ENCODING, "gzip")
                    .header(reqwest::header::ACCEPT, "application/json")
                    .header(
                        reqwest::header::USER_AGENT,
                        endpoint::system_http_agent(&values),
                    )
                    .body(body);
                for (name, value) in &signed.headers {
                    req = req.header(name.as_str(), value.as_str());
                }
                ("POST", target, req)
            }
            DiagVariant::VideoTab => {
                let mut query = endpoint::query_current_app(&values);
                query.extend(endpoint::video_tab_values(video_id));
                let host = if base.starts_with("http://") || base.starts_with("https://") {
                    base
                } else {
                    endpoint::PRIMARY_MODEL_HOST
                };
                let target = endpoint::video_tab_endpoint(host);
                let signed = sign_video_tab_get(&values, &target, &query);
                let mut req = client
                    .get(&signed.url)
                    .header(reqwest::header::USER_AGENT, crate::crypto::VIDEO_UA)
                    .header(reqwest::header::ACCEPT, "application/json; charset=utf-8");
                for (name, value) in &signed.headers {
                    req = req.header(name.as_str(), value.as_str());
                }
                ("GET", target, req)
            }
            DiagVariant::Single => {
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
                let mut profile: BTreeMap<String, String> = values
                    .iter()
                    .filter(|(k, _)| ALLOWED.contains(&k.as_str()))
                    .map(|(k, v)| (k.clone(), v.clone()))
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
                let map: crate::crypto::DeviceMap = profile.into_iter().collect();
                let query = Signer::encode_query(&map);
                let payload = format!(
                    r#"{{"biz_param":{{"need_all_video_definition":true,"video_platform":3}},"content_type":1,"video_id":"{video_id}"}}"#
                );
                let target = endpoint::single_model_endpoint(base);
                let url = format!("{target}?{query}");
                let ua = crate::crypto::VIDEO_UA.replace("/71332", "/73532");
                let nonce: [u8; 11] = rand::random();
                let signature = PlayerSignature.headers(
                    &query,
                    Some(payload.as_bytes()),
                    &diag_id.device_id,
                    now,
                    &nonce,
                );
                let mut req = client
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
                    req = req.header(name.as_str(), value.as_str());
                }
                ("POST", target, req)
            }
            _ => {
                let host = if variant == DiagVariant::HostSinfonlinea {
                    endpoint::PRIMARY_MODEL_HOST
                } else {
                    base
                };
                let query = endpoint::query_playback_v5(&values);
                let target = endpoint::player_endpoint(host);
                let payload = player_payload(video_id);
                let body = gzip_json(&payload);
                let dev_map: crate::crypto::DeviceMap = values
                    .iter()
                    .map(|(k, v)| (k.clone(), v.clone()))
                    .collect();
                let signer = if variant == DiagVariant::LegacySigner {
                    V5Signer::new_legacy(
                        Box::new(now_ms),
                        dev_map,
                        Box::new(random_unit),
                        process_nonce(),
                    )
                } else {
                    V5Signer::new(
                        Box::new(now_ms),
                        dev_map,
                        Box::new(random_unit),
                        process_nonce(),
                    )
                };
                let signed = signer.sign_playback(&target, &query.to_vec(), Some(&body), now_ms());
                let ua = endpoint::playback_v5_ua(&values);

                let mut req = client
                    .post(&signed.url)
                    .header(reqwest::header::CONTENT_ENCODING, "gzip")
                    .body(body);
                for (name, value) in &signed.headers {
                    req = req.header(name.as_str(), value.as_str());
                }
                req = req.header(reqwest::header::USER_AGENT, ua);
                ("POST", target, req)
            }
        };

        let attach_reg_cookies = matches!(
            variant,
            DiagVariant::Cookies | DiagVariant::DeviceToken | DiagVariant::Reg74332
        );
        if let Some(raw_cookie) = cookie_override {
            request = request.header(reqwest::header::COOKIE, raw_cookie);
            cookie_names_sent.push("<override>".into());
        } else if attach_reg_cookies && !diag_id.cookies.is_empty() {
            let joined = diag_id
                .cookies
                .iter()
                .map(|(k, v)| format!("{k}={v}"))
                .collect::<Vec<_>>()
                .join("; ");
            cookie_names_sent = diag_id.cookies.iter().map(|(k, _)| k.clone()).collect();
            request = request.header(reqwest::header::COOKIE, joined);
        }

        if variant == DiagVariant::DeviceToken {
            if !diag_id.device_token.is_empty() {
                request = request.header("x-tt-token", &diag_id.device_token);
                extra_headers_sent.push("x-tt-token".into());
            }
            request = request.header("sdk-version", "2");
            request = request.header("x-ss-dp", "8662");
            extra_headers_sent.push("sdk-version=2".into());
            extra_headers_sent.push("x-ss-dp=8662".into());
        }

        let response = request
            .send()
            .await
            .map_err(|e| EngineError::Http(e.to_string()))?;
        let http_version = format!("{:?}", response.version());
        let status = response.status().as_u16();
        let headers: Vec<(String, String)> = response
            .headers()
            .iter()
            .map(|(name, value)| {
                (
                    name.as_str().to_string(),
                    value.to_str().unwrap_or("<non-utf8>").to_string(),
                )
            })
            .collect();
        let bytes = response
            .bytes()
            .await
            .map_err(|e| EngineError::Http(e.to_string()))?;
        let body_len = bytes.len();
        let text = String::from_utf8_lossy(&bytes);
        let body_preview: String = text.chars().take(300).collect();

        let rendition_count = serde_json::from_str::<Value>(&text).ok().map(|root| {
            let data = root.get("data");
            let model = match variant {
                DiagVariant::VideoTab => data.and_then(|d| parse::tab_model(d, video_id)),
                DiagVariant::Single => data.and_then(single_model),
                DiagVariant::V5Single => data
                    .and_then(|d| parse::model(d, video_id))
                    .or_else(|| data.and_then(single_model)),
                _ => data.and_then(|d| parse::model(d, video_id)),
            };
            model
                .as_ref()
                .map(parse::renditions)
                .map(|r| r.len())
                .unwrap_or_else(|| parse::renditions(&root).len())
        });

        Ok(DiagReport {
            variant: variant.as_str().to_string(),
            method: method.to_string(),
            target,
            http_version,
            status,
            headers,
            body_len,
            body_preview,
            rendition_count,
            cookie_names_sent,
            extra_headers_sent,
        })
    }
}
