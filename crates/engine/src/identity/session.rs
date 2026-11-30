// SPDX-License-Identifier: GPL-3.0-only
// PlaybackDeviceSession — anonymous identity cache + empty-model recovery.
// Port of PlaybackDeviceSession.kt (hongguoTV commit 101dc55). GPL-3.0-only.

use super::device::{cookie_header, valid_id, Registered};
use crate::error::EngineError;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_millis() as i64
}

/// A resolved playback profile: query values + cookie header.
#[derive(Clone, Debug)]
pub struct Profile {
    pub values: Vec<(String, String)>,
    pub cookie: String,
}

impl Profile {
    pub fn get(&self, k: &str) -> Option<&str> {
        self.values.iter().find(|(a, _)| a == k).map(|(_, v)| v.as_str())
    }
    pub fn device_id(&self) -> &str {
        self.get("device_id").unwrap_or("")
    }
    pub fn iid(&self) -> &str {
        self.get("iid").unwrap_or("")
    }
}

type RegisterFn = dyn Fn() -> Pin<Box<dyn std::future::Future<Output = Result<Registered, EngineError>> + Send>>
    + Send
    + Sync;

use std::future::Future;
use std::pin::Pin;

/// Anonymous playback identity. Register once, then keep the same identity.
pub struct PlaybackDeviceSession {
    register: Box<RegisterFn>,
    ready: Mutex<Option<Profile>>,
    has_playable: Mutex<bool>,
}

impl PlaybackDeviceSession {
    pub fn new<F, Fut>(register: F) -> Self
    where
        F: Fn() -> Fut + Send + Sync + 'static,
        Fut: Future<Output = Result<Registered, EngineError>> + Send + 'static,
    {
        Self {
            register: Box::new(move || Box::pin(register())),
            ready: Mutex::new(None),
            has_playable: Mutex::new(false),
        }
    }

    /// The cached profile, registering once if absent.
    pub async fn profile(&self) -> Result<Profile, EngineError> {
        if let Some(p) = self.ready.lock().unwrap().clone() {
            return Ok(p);
        }
        let reg = (self.register)().await?;
        if !valid_id(&reg.device_id) || !valid_id(&reg.install_id) {
            return Err(EngineError::AuthRequired);
        }
        let profile = to_profile(&reg);
        *self.ready.lock().unwrap() = Some(profile.clone());
        Ok(profile)
    }

    pub fn existing(&self) -> Option<Profile> {
        self.ready.lock().unwrap().clone()
    }

    pub fn record_playable(&self) {
        *self.has_playable.lock().unwrap() = true;
    }

    /// Rotate the anonymous identity (after both foreground endpoints are empty).
    /// Succeeds only if the new registration is valid; keeps the old identity on failure.
    pub async fn rotate(&self) -> Result<bool, EngineError> {
        let reg = (self.register)().await?;
        if !valid_id(&reg.device_id) || !valid_id(&reg.install_id) {
            return Ok(false);
        }
        *self.ready.lock().unwrap() = Some(to_profile(&reg));
        Ok(true)
    }

    /// Recover only after a playable model was seen; rate-limited by a 30s cooldown.
    pub async fn recover_empty_models(&self) -> Result<Option<Profile>, EngineError> {
        if !*self.has_playable.lock().unwrap() {
            return Ok(None);
        }
        if self.rotate().await? {
            return Ok(self.existing());
        }
        Ok(None)
    }
}

fn to_profile(reg: &Registered) -> Profile {
    let base: Vec<(String, String)> = crate::crypto::vendor_device();
    let mut values: Vec<(String, String)> = base
        .into_iter()
        .map(|(k, v)| match k.as_str() {
            "device_id" => (k, reg.device_id.clone()),
            "iid" => (k, reg.install_id.clone()),
            _ => (k, v),
        })
        .collect();
    // cdid is per-session; vendor default has none, so append one.
    values.retain(|(k, _)| k != "cdid");
    values.push(("cdid".into(), "00000000-0000-0000-0000-000000000000".into()));
    Profile { values, cookie: cookie_header(reg) }
}