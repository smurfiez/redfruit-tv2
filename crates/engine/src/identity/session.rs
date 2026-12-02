// SPDX-License-Identifier: GPL-3.0-only
//! Playback device session — anonymous identity lifecycle + empty-model recovery.
//!
//! Port of PlaybackDeviceSession.kt (hongguoTV commit 101dc55): one identity is
//! registered, cached, rotated at most once per cooldown when every playback
//! model came back empty, and persisted through [`DeviceStore`].
//! GPL-3.0-only.

use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

use super::device::{self, DeviceIdentity, DeviceStore, MemoryDeviceStore, Registered};
use super::register::{self, Registration};
use crate::error::EngineError;
use crate::http::HttpClient;
use crate::scope::RequestScope;

/// `EMPTY_MODEL_PREFETCH_PAUSE_MILLIS` (`PlaybackDeviceSession.kt:37`).
pub const EMPTY_MODEL_PREFETCH_PAUSE_MS: u64 = 5_000;
/// `EMPTY_MODEL_RECOVERY_COOLDOWN_NANOS` = 30s (`PlaybackDeviceSession.kt:38`).
pub const EMPTY_MODEL_RECOVERY_COOLDOWN_MS: u64 = 30_000;
/// After every playback-model route answered with an empty 200, stop asking for
/// a while. The vendor throttles model requests per client, so a retry storm
/// burns the whole budget and guarantees the next play also fails.
///
/// Adaptive backoff: 15 s on the first all-empty failure, escalating to 60 s on
/// consecutive all-empty failures, and cleared once any playable model succeeds.
pub const EMPTY_MODEL_BACKOFF_INITIAL_MS: u64 = 15_000;
pub const EMPTY_MODEL_BACKOFF_MAX_MS: u64 = 60_000;

/// The cookie-bearing view of a session (`PlaybackDeviceSession.Profile`).
#[derive(Clone, Debug)]
pub struct SessionProfile {
    pub device_id: String,
    pub install_id: String,
    pub cookie: String,
}

#[derive(Debug, Default)]
struct State {
    identity: Option<DeviceIdentity>,
    cookie: String,
    /// `Profile.hasPlayableModel` — recovery only applies to a session that once worked.
    has_playable_model: bool,
    /// `Profile.emptyPrimaryModelAt` — prefetch pause anchor.
    empty_primary_at_ms: Option<u64>,
    /// `emptyModelRecoveryAt` — shared rotation cooldown.
    recovery_at_ms: Option<u64>,
    /// Consecutive all-models-empty failures since the last playable model.
    consecutive_empty_models: u32,
    /// No playback-model request may run before this instant.
    models_empty_until_ms: Option<u64>,
}

/// Anonymous playback identity, shared by every repository instance
/// (`PlaybackDeviceSession.shared`).
pub struct PlaybackDeviceSession {
    state: Arc<Mutex<State>>,
    store: Arc<dyn DeviceStore>,
    register_url: String,
}

impl PlaybackDeviceSession {
    /// Build a session that persists through `store` and registers against
    /// `register_url` (the vendor endpoint, or a local mock in tests).
    pub fn new(store: Arc<dyn DeviceStore>, register_url: impl Into<String>) -> Self {
        let identity = store.load().filter(DeviceIdentity::is_valid);
        Self {
            state: Arc::new(Mutex::new(State {
                identity,
                ..State::default()
            })),
            store,
            register_url: register_url.into(),
        }
    }

    /// Build a session that registers against the vendor endpoint.
    pub fn with_store(store: Arc<dyn DeviceStore>) -> Self {
        Self::new(store, device::url())
    }

    /// The already-known identity, without any network call
    /// (`PlaybackDeviceSession.existing`).
    pub fn existing(&self) -> Option<DeviceIdentity> {
        self.state().identity.clone()
    }

    /// Return the cached identity, or register one and persist it
    /// (`PlaybackDeviceSession.profile`).
    pub async fn get_or_register(
        &self,
        http: &HttpClient,
        scope: &RequestScope,
    ) -> Result<DeviceIdentity, EngineError> {
        if let Some(identity) = self.existing() {
            return Ok(identity);
        }
        let registration = self.rotate(http, scope).await?;
        Ok(registration.identity)
    }

    /// Single bounded recovery when every primary + fallback playback model
    /// returned an empty 200 (`PlaybackDeviceSession.recoverEmptyModels`).
    ///
    /// `Ok(None)` means "do not retry": either the session never had a playable
    /// model, a rotation already happened inside the cooldown window, or the
    /// rotation itself failed (the failed identity is kept).
    pub async fn recover_empty_models(
        &self,
        http: &HttpClient,
        failed: &DeviceIdentity,
        scope: &RequestScope,
    ) -> Result<Option<DeviceIdentity>, EngineError> {
        scope.ensure_active()?;
        let now = now_ms();
        {
            let mut state = self.state();
            if let Some(current) = state.identity.as_ref() {
                // Another caller already replaced the failed identity: reuse it.
                if current.device_id != failed.device_id || current.install_id != failed.install_id
                {
                    return Ok(Some(current.clone()));
                }
            }
            // Empty responses alone do not establish expiry; keep fresh sessions.
            if !state.has_playable_model {
                return Ok(None);
            }
            if let Some(at) = state.recovery_at_ms {
                if now.saturating_sub(at) < EMPTY_MODEL_RECOVERY_COOLDOWN_MS {
                    return Ok(None);
                }
            }
            // Anchored before the attempt so failures also respect the cooldown.
            state.recovery_at_ms = Some(now);
        }

        match self.rotate(http, scope).await {
            Ok(registration) => Ok(Some(registration.identity)),
            Err(_) => Ok(None),
        }
    }

    /// `Profile.recordPlayableModel`: the identity can serve playback again, which
    /// also ends any empty-primary pause and resets the all-empty backoff.
    pub fn record_playable_model(&self) {
        let mut state = self.state();
        state.has_playable_model = true;
        state.empty_primary_at_ms = None;
        state.models_empty_until_ms = None;
        state.consecutive_empty_models = 0;
    }

    /// `Profile.recordEmptyPrimaryModel`.
    pub fn record_empty_primary(&self, now_ms: u64) {
        self.state().empty_primary_at_ms = Some(now_ms);
    }

    /// Every playback-model route answered with an empty 200. Stop asking for
    /// [`EMPTY_MODEL_BACKOFF_INITIAL_MS`] on the first failure, escalating to
    /// [`EMPTY_MODEL_BACKOFF_MAX_MS`] on consecutive failures, so the client does
    /// not burn the vendor's request budget on retries.
    pub fn note_all_models_empty(&self) {
        let mut state = self.state();
        let backoff_ms = if state.consecutive_empty_models == 0 {
            EMPTY_MODEL_BACKOFF_INITIAL_MS
        } else {
            EMPTY_MODEL_BACKOFF_MAX_MS
        };
        state.consecutive_empty_models = state.consecutive_empty_models.saturating_add(1);
        state.models_empty_until_ms = Some(now_ms() + backoff_ms);
    }

    /// Remaining milliseconds in the all-models-empty backoff window, or `0` if
    /// no backoff is active.
    pub fn models_backoff_remaining_ms(&self) -> u64 {
        self.state()
            .models_empty_until_ms
            .map(|until| until.saturating_sub(now_ms()))
            .unwrap_or(0)
    }

    /// Inside the all-models-empty backoff window.
    pub fn models_backed_off(&self) -> bool {
        self.models_backoff_remaining_ms() > 0
    }

    /// `Profile.shouldDeferPlaybackPrefetch`.
    pub fn should_defer_prefetch(&self, now_ms: u64) -> bool {
        self.state()
            .empty_primary_at_ms
            .map(|at| now_ms >= at && now_ms - at < EMPTY_MODEL_PREFETCH_PAUSE_MS)
            .unwrap_or(false)
    }

    /// The cookie-bearing profile, if an identity is already known.
    pub fn session_profile(&self) -> Option<SessionProfile> {
        let state = self.state();
        state.identity.as_ref().map(|identity| SessionProfile {
            device_id: identity.device_id.clone(),
            install_id: identity.install_id.clone(),
            cookie: state.cookie.clone(),
        })
    }

    /// Register a replacement identity and adopt it
    /// (`PlaybackDeviceSession.rotate`).
    async fn rotate(
        &self,
        http: &HttpClient,
        scope: &RequestScope,
    ) -> Result<Registration, EngineError> {
        scope.ensure_active()?;
        let now = now_ms();
        let mut rnd = [0u8; 32];
        {
            use rand::RngCore;
            rand::thread_rng().fill_bytes(&mut rnd);
        }
        let registration = register::register_identity_at(
            http,
            &self.register_url,
            &device::default_device(),
            now as i64,
            &rnd,
        )
        .await?;
        scope.ensure_active()?;
        if !registration.identity.is_valid() {
            return Err(EngineError::UpstreamRejected { code: 0 });
        }
        self.store.save(&registration.identity)?;

        let mut state = self.state();
        state.cookie = cookie_from(&registration.registered);
        state.identity = Some(registration.identity.clone());
        // A rotated identity has served nothing yet.
        state.has_playable_model = false;
        state.empty_primary_at_ms = None;
        Ok(registration)
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// Build a session from an optional registered device; returns Err if no valid ID.
pub fn from_registered(maybe: Option<Registered>) -> Result<PlaybackDeviceSession, EngineError> {
    let registered =
        maybe.ok_or_else(|| EngineError::InvalidModel("no registered device".into()))?;
    let identity = DeviceIdentity {
        device_id: registered.device_id.clone(),
        install_id: registered.install_id.clone(),
        cdid: String::new(),
        secret_key: String::new(),
        openudid: String::new(),
        created_at_ms: now_ms(),
    };
    if !identity.is_valid() {
        return Err(EngineError::UpstreamRejected { code: 0 });
    }
    let store: Arc<dyn DeviceStore> = Arc::new(MemoryDeviceStore::new(Some(identity.clone())));
    let session = PlaybackDeviceSession::new(store, device::url());
    {
        let mut state = session.state();
        state.cookie = cookie_from(&registered);
    }
    Ok(session)
}

/// `PlaybackDeviceSession.toProfile`: only the four cookies playback echoes back.
fn cookie_from(registered: &Registered) -> String {
    registered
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
        .join("; ")
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}
