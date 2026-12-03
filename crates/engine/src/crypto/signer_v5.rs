// SPDX-License-Identifier: GPL-3.0-only
// V5 signer (Android v04.10.03 Medusa + Helios + Khronos).
// Port of Signer.kt `medusaV5`/`signPlayback`/`hashF13` (mobileV5=true),
// V5Constants.kt and MobilePlayback.kt (hongguoTV commit 101dc55). GPL-3.0-only.

use super::{DeviceMap, Signer};

/// A signed request ready to send upstream.
#[derive(Clone, Debug)]
pub struct SignedRequest {
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Option<Vec<u8>>,
}

impl SignedRequest {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }
}

/// Mobile V5 signer. `random` is injected for deterministic tests (constant 0.5
/// in the golden playback fixtures); production uses `rand::random`.
pub struct V5Signer {
    inner: Signer,
}

impl V5Signer {
    pub fn new(
        clock: Box<dyn Fn() -> i64>,
        device: DeviceMap,
        random: Box<dyn FnMut() -> f64>,
        process_nonce: String,
    ) -> Self {
        Self {
            inner: Signer::new(clock, device, random, process_nonce, true),
        }
    }

    /// Pre-PR#122 `v04.10.03` envelope shape (14 `env.device` fields, bare
    /// process nonce, no `f16`). Reproduces the `signing-v5-playback-312.json`
    /// wire oracle together with `with_v5_field21(312)`.
    pub fn new_legacy(
        clock: Box<dyn Fn() -> i64>,
        device: DeviceMap,
        random: Box<dyn FnMut() -> f64>,
        process_nonce: String,
    ) -> Self {
        Self {
            inner: Signer::new(clock, device, random, process_nonce, true).with_legacy_envelope(),
        }
    }

    /// Overrides the Medusa V5 wire field 21 (default `V5_FIELD21` = 369).
    /// The historical `312` golden fixture passes `312` here.
    pub fn with_v5_field21(mut self, value: i64) -> Self {
        self.inner = self.inner.with_v5_field21(value);
        self
    }

    /// Bounded ticket search (<= 1024) selecting branch 12; mobileV5 keeps only
    /// x-khronos / x-helios / x-medusa.
    pub fn sign_playback(
        &self,
        base: &str,
        values: &DeviceMap,
        body: Option<&[u8]>,
        now: i64,
    ) -> SignedRequest {
        let (url, headers, body) = self.inner.sign_playback(base, values, body, now);
        SignedRequest { url, headers, body }
    }

    pub fn hash_f13(&self, query: &[u8], body: &[u8], ts: i32) -> [u8; 20] {
        self.inner.hash_f13(query, body, ts)
    }

    /// V5 `video_tab` GET fallback (Issue #83): empty-bytes signing, no stub/body.
    pub fn sign_video_tab_get(&self, base: &str, values: &DeviceMap, now: i64) -> SignedRequest {
        let (url, headers, body) = self.inner.sign_video_tab_get(base, values, now);
        SignedRequest { url, headers, body }
    }

    pub fn branch(&self, query: &str, body: Option<&[u8]>, ts: i32) -> i32 {
        self.inner.branch(query, body, ts)
    }

    pub fn medusa(&self, url: &str, body: Option<&[u8]>, ts: i32, identity: Option<&DeviceMap>) -> String {
        self.inner.medusa(url, body, ts, identity)
    }
}