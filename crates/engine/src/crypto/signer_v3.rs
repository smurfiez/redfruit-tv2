// SPDX-License-Identifier: GPL-3.0-only
// V3 signer (Catalog/search Medusa + Helios + Gorgon).
// Port of Signer.kt `medusa`/`sign`/`gorgon`/`helios` (mobileV5=false),
// AesV3.kt v3 variant (hongguoTV commit 101dc55). GPL-3.0-only.

use super::{DeviceMap, Signer};
use crate::crypto::signer_v5::SignedRequest;

/// Legacy (non-mobile) signer used by catalog/search endpoints.
pub struct V3Signer {
    inner: Signer,
}

impl V3Signer {
    pub fn new(
        clock: Box<dyn Fn() -> i64>,
        device: DeviceMap,
        random: Box<dyn FnMut() -> f64>,
        process_nonce: String,
    ) -> Self {
        Self {
            inner: Signer::new(clock, device, random, process_nonce, false),
        }
    }

    pub fn sign(
        &self,
        base: &str,
        values: &DeviceMap,
        body: Option<&[u8]>,
        identity: Option<&DeviceMap>,
        playback: bool,
    ) -> SignedRequest {
        let (url, headers, body) = self.inner.sign(base, values, body, identity, playback);
        SignedRequest { url, headers, body }
    }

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

    pub fn branch(&self, query: &str, body: Option<&[u8]>, ts: i32) -> i32 {
        self.inner.branch(query, body, ts)
    }

    pub fn gorgon(&self, query: &str, body: Option<&[u8]>, ts: i32, random: i32) -> String {
        self.inner.gorgon(query, body, ts, random)
    }

    pub fn helios(&self, ts: i32) -> String {
        self.inner.helios(ts)
    }

    pub fn medusa(&self, url: &str, body: Option<&[u8]>, ts: i32, identity: Option<&DeviceMap>) -> String {
        self.inner.medusa(url, body, ts, identity)
    }
}