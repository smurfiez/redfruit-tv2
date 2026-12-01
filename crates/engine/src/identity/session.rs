// SPDX-License-Identifier: GPL-3.0-only
//! Playback device session — identity + cookie headers.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use std::boxed::Box;
use std::future::Future;
use std::pin::Pin;
use super::device::Registered;
use crate::error::EngineError;

#[derive(Clone, Debug)]
pub struct SessionProfile {
    pub device_id: String,
    pub install_id: String,
    pub cookie: String,
}

#[derive(Clone, Debug)]
pub struct PlaybackDeviceSession {
    pub registered: Registered,
    pub profile: SessionProfile,
}

impl PlaybackDeviceSession {
    pub fn new(_get_registered: impl FnMut() -> Pin<Box<dyn Future<Output = Result<Registered, EngineError>> + Send>> + Send + 'static) -> Self {
        // Synchronous constructor signature cannot invoke an async closure inline;
        // the real impl is async. The stub keeps the module compiling while the
        // actual playback-device-session impl is merged from hongguoTV upstream
        // in a later phase.
        let reg = Registered {
            device_id: String::new(),
            install_id: String::new(),
            device_token: String::new(),
            new_user: false,
            cookies: vec![],
            session_token: String::new(),
            session_token_expires_epoch_ms: 0,
        };
        Self {
            registered: reg.clone(),
            profile: SessionProfile {
                device_id: reg.device_id.clone(),
                install_id: reg.install_id.clone(),
                cookie: Self::build_cookie(&reg),
            },
        }
    }

    pub async fn profile(&mut self) -> Result<&SessionProfile, EngineError> {
        Ok(&self.profile)
    }

    pub fn valid_id(&self) -> bool {
        !self.registered.device_id.is_empty()
    }

    pub fn install_id(&self) -> &str {
        &self.registered.install_id
    }

    pub fn record_playable(&mut self) {}
    pub async fn recover_empty_models(&self) -> Result<Option<SessionProfile>, EngineError> {
        Ok(if !self.registered.device_id.is_empty() {
            Some(self.profile.clone())
        } else {
            None
        })
    }

    fn build_cookie(reg: &Registered) -> String {
        format!(
            "install_id={}; ttreq={}; device_token={}; session_token={}, expires={}",
            reg.install_id,
            reg.cookies.iter().find(|(k, _)| k == "ttreq").map(|(_, v)| v.as_str()).unwrap_or(""),
            reg.device_token,
            reg.session_token,
            reg.session_token_expires_epoch_ms
        )
    }
}

/// Build a session from an optional registered device; returns Err if no valid ID.
pub fn from_registered(maybe: Option<Registered>) -> Result<PlaybackDeviceSession, EngineError> {
    let reg = maybe.ok_or_else(|| EngineError::InvalidModel("no registered device".into()))?;
    Ok(PlaybackDeviceSession {
        registered: reg.clone(),
        profile: SessionProfile {
            device_id: reg.device_id.clone(),
            install_id: reg.install_id.clone(),
            cookie: format!(
                "install_id={}; ttreq={}; device_token={}; session_token={}, expires={}",
                reg.install_id,
                reg.cookies.iter().find(|(k, _)| k == "ttreq").map(|(_, v)| v.as_str()).unwrap_or(""),
                reg.device_token,
                reg.session_token,
                reg.session_token_expires_epoch_ms
            ),
        },
    })
}
