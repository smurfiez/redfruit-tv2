// SPDX-License-Identifier: GPL-3.0-only
//! Anonymous device identity + `ttEncrypt(gzip(JSON))` registration envelope.
//!
//! Port of hongguoTV commit 101dc55:
//! - `DeviceRegister.kt` — `payload` / `headers` / `ttEncrypt` / `parse` / `url`
//! - `PlayerSource.kt` — `substituteDevice` (placeholder spellings)
//! - `PlaybackDeviceSession.kt` — validity rule for `device_id` / `install_id`
//!
//! GPL-3.0-only.

use std::collections::BTreeMap;
use std::io::Write;
use std::sync::Mutex;

use aes::cipher::{BlockEncrypt, KeyInit};
use flate2::write::GzEncoder;
use flate2::Compression;
use sha2::{Digest, Sha512};

use crate::error::EngineError;

/// Registration host (`DeviceRegister.kt:47`).
pub const REGISTER_HOST: &str = "https://log5-applog-lf.fqnovel.com";
/// Registration path (`DeviceRegister.kt:48`).
pub const REGISTER_PATH: &str = "/service/2/device_register/";
/// Registration query (`DeviceRegister.kt:49-50`).
const REGISTER_QUERY: &str =
    "?tt_data=a&cronet_version=8d40f833_2026-03-03&ttnet_version=4.2.243.31-douyin&use_store_region_cookie=1";

/// `ttEncrypt` fixed prefix, the `libEncryptor.so` magic (`DeviceRegister.kt:52`).
const TT_MAGIC: [u8; 6] = [0x74, 0x63, 0x05, 0x10, 0x00, 0x00];

/// `ttEncrypt` KDF salt (`DeviceRegister.kt:54-57`); the same constant is used by
/// `MediaCrypto.decryptUrl`.
const KDF_SALT: [u8; 64] = [
    0x4d, 0xd4, 0xc2, 0xe6, 0xb8, 0x31, 0x62, 0x09, 0x0e, 0x52, 0xb3, 0xc7, 0xa6, 0x73, 0x3b, 0xa4,
    0x1c, 0xb2, 0x46, 0x2b, 0x82, 0x9a, 0xb5, 0x8a, 0x19, 0x6b, 0x39, 0xdb, 0x57, 0x17, 0x75, 0x24,
    0xf4, 0x9b, 0xaf, 0x7f, 0x08, 0xe8, 0xd6, 0x8d, 0x26, 0xa7, 0x2e, 0x37, 0xc1, 0xa9, 0x5a, 0x2f,
    0x1f, 0x05, 0xa5, 0x18, 0x92, 0xae, 0xf2, 0x94, 0x97, 0x32, 0xb6, 0x2a, 0x38, 0xaa, 0xdd, 0x58,
];

/// One successful registration reply (`DeviceRegister.Registered`).
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Registered {
    pub device_id: String,
    pub install_id: String,
    pub device_token: String,
    pub new_user: bool,
    pub cookies: Vec<(String, String)>,
    pub session_token: String,
    pub session_token_expires_epoch_ms: i64,
}

/// The persisted anonymous device identity (`PlayerDevice` in `DeviceRegistrar.kt`).
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize, PartialEq, Eq)]
pub struct DeviceIdentity {
    pub device_id: String,
    pub install_id: String,
    pub cdid: String,
    pub secret_key: String,
    pub openudid: String,
    pub created_at_ms: u64,
}

impl DeviceIdentity {
    /// Replace the five identity placeholders (`PlayerSource.substituteDevice`,
    /// `PlayerSource.kt:92-98`). An empty `openudid` falls back to `device_id`.
    pub fn substitute(&self, template: &str) -> String {
        let openudid = if self.openudid.is_empty() {
            self.device_id.as_str()
        } else {
            self.openudid.as_str()
        };
        template
            .replace("{device_id}", &self.device_id)
            .replace("{install_id}", &self.install_id)
            .replace("{secret_key}", &self.secret_key)
            .replace("{cdid}", &self.cdid)
            .replace("{openudid}", openudid)
    }

    /// Non-empty, non-`"0"`, all-digits `device_id` and `install_id`
    /// (`PlaybackDeviceSession.validDevice`).
    pub fn is_valid(&self) -> bool {
        is_numeric_id(&self.device_id) && is_numeric_id(&self.install_id)
    }
}

fn is_numeric_id(value: &str) -> bool {
    !value.is_empty() && value != "0" && value.bytes().all(|b| b.is_ascii_digit())
}

/// Persistence slot for the anonymous identity (`PlayerDeviceStore` in
/// `DeviceRegistrar.kt`).
pub trait DeviceStore: Send + Sync {
    fn load(&self) -> Option<DeviceIdentity>;
    fn save(&self, identity: &DeviceIdentity) -> Result<(), EngineError>;
    fn clear(&self) -> Result<(), EngineError>;
}

/// In-process [`DeviceStore`] (tests + a session seeded from a known identity).
#[derive(Debug, Default)]
pub struct MemoryDeviceStore {
    slot: Mutex<Option<DeviceIdentity>>,
}

impl MemoryDeviceStore {
    pub fn new(identity: Option<DeviceIdentity>) -> Self {
        Self {
            slot: Mutex::new(identity),
        }
    }

    fn slot(&self) -> std::sync::MutexGuard<'_, Option<DeviceIdentity>> {
        self.slot.lock().unwrap_or_else(|e| e.into_inner())
    }
}

impl DeviceStore for MemoryDeviceStore {
    fn load(&self) -> Option<DeviceIdentity> {
        self.slot().clone()
    }

    fn save(&self, identity: &DeviceIdentity) -> Result<(), EngineError> {
        *self.slot() = Some(identity.clone());
        Ok(())
    }

    fn clear(&self) -> Result<(), EngineError> {
        *self.slot() = None;
        Ok(())
    }
}

/// The static vendor device map (`VendorConstants.device`).
pub fn default_device() -> BTreeMap<String, String> {
    crate::crypto::vendor_device().into_iter().collect()
}

/// Registration headers (`DeviceRegister.headers`). Deliberately NO signature
/// headers — the vendor rejects signed registration requests (`DeviceRegister.kt:180-202`).
pub fn headers(body: &[u8], dev: &BTreeMap<String, String>, now: i64) -> Vec<(String, String)> {
    let user_agent = pick(dev, "user_agent").unwrap_or(crate::crypto::APP_UA);
    let pairs = [
        ("User-Agent", user_agent.to_string()),
        (
            "Content-Type",
            "application/octet-stream;tt-data=a".to_string(),
        ),
        ("log-encode-type", "gzip".to_string()),
        ("x-ss-dp", "8662".to_string()),
        ("x-ss-req-ticket", now.to_string()),
        ("x-vc-bdturing-sdk-version", "4.0.3.cn".to_string()),
        ("lc", "101".to_string()),
        ("sdk-version", "2".to_string()),
        ("passport-sdk-version", "5051452".to_string()),
        ("x-neptune", "-8|50:51:59:30:40:47:49:39".to_string()),
        (
            "x-ss-stub",
            crate::crypto::hex_encode_upper(&crate::crypto::md5(body)),
        ),
    ];
    pairs.into_iter().map(|(k, v)| (k.to_string(), v)).collect()
}

/// The real registration endpoint (`DeviceRegister.url`, `DeviceRegister.kt:204`).
pub fn url() -> String {
    format!("{REGISTER_HOST}{REGISTER_PATH}{REGISTER_QUERY}")
}

/// Like [`url`] but with the host replaced, so tests (or a proxy) can point
/// anonymous registration at a local server without rebuilding.
pub fn url_with_base(base: &str) -> String {
    format!("{base}{REGISTER_PATH}{REGISTER_QUERY}")
}

/// Build the registration body: `ttEncrypt(gzip(JSON))` (`DeviceRegister.payload`).
pub fn payload(device: &BTreeMap<String, String>, now: i64, rnd: &[u8; 32]) -> Vec<u8> {
    let json = body_json(device, now, rnd);
    tt_encrypt(&gzip(json.as_bytes()), rnd)
}

/// `ttEncrypt`: `MAGIC || rnd[32] || AES-128-CBC(SHA512(SHA512(rnd)+KDF_SALT)[..32],
/// PKCS7(SHA512(data) || data))` (`DeviceRegister.kt:74-90`).
pub fn tt_encrypt(data: &[u8], rnd: &[u8; 32]) -> Vec<u8> {
    let derived = {
        let inner = sha512(rnd);
        let mut buf = Vec::with_capacity(128);
        buf.extend_from_slice(&inner);
        buf.extend_from_slice(&KDF_SALT);
        sha512(&buf)
    };
    let mut plain = Vec::with_capacity(64 + data.len() + 16);
    plain.extend_from_slice(&sha512(data));
    plain.extend_from_slice(data);
    let pad = 16 - (plain.len() % 16);
    plain.resize(plain.len() + pad, pad as u8);

    let cipher = aes::Aes128::new((&derived[..16]).into());
    let mut prev: [u8; 16] = derived[16..32].try_into().expect("16-byte IV");
    let mut out = Vec::with_capacity(38 + plain.len());
    out.extend_from_slice(&TT_MAGIC);
    out.extend_from_slice(rnd);
    for at in (0..plain.len()).step_by(16) {
        let mut block = [0u8; 16];
        for (i, byte) in plain[at..at + 16].iter().enumerate() {
            block[i] = byte ^ prev[i];
        }
        cipher.encrypt_block((&mut block).into());
        out.extend_from_slice(&block);
        prev = block;
    }
    out
}

/// Gzip with a zeroed mtime so the same JSON always produces the same bytes.
pub fn gzip(data: &[u8]) -> Vec<u8> {
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder
        .write_all(data)
        .expect("gzip into an in-memory Vec cannot fail");
    encoder
        .finish()
        .expect("gzip into an in-memory Vec cannot fail")
}

fn sha512(data: &[u8]) -> [u8; 64] {
    let mut h = Sha512::new();
    h.update(data);
    h.finalize().into()
}

/// Deterministic UUID-shaped id derived from the registration seed, used for the
/// fields `DeviceRegister.payload` fills with `UUID.randomUUID()`.
pub fn derive_uuid(seed: &[u8; 32], label: &str) -> String {
    let block = seed_block(seed, label);
    let mut raw = [0u8; 16];
    raw.copy_from_slice(&block[..16]);
    raw[6] = (raw[6] & 0x0f) | 0x40; // version 4
    raw[8] = (raw[8] & 0x3f) | 0x80; // RFC 4122 variant
    let hex = crate::crypto::hex_encode(&raw);
    format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32]
    )
}

/// 16 hex chars, matching `UUID.randomUUID().toString().replace("-","").take(16)`.
pub fn derive_openudid(seed: &[u8; 32]) -> String {
    let block = seed_block(seed, "openudid");
    crate::crypto::hex_encode(&block[..8])
}

fn seed_block(seed: &[u8; 32], label: &str) -> [u8; 64] {
    let mut h = Sha512::new();
    h.update(seed);
    h.update(label.as_bytes());
    h.finalize().into()
}

enum Json<'a> {
    Str(&'a str),
    Num(i64),
    Bool(bool),
    Raw(&'a str),
}

fn write_json_object(out: &mut String, fields: &[(&str, Json<'_>)]) {
    out.push('{');
    for (i, (key, value)) in fields.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        write_json_string(out, key);
        out.push(':');
        match value {
            Json::Str(s) => write_json_string(out, s),
            Json::Num(n) => out.push_str(&n.to_string()),
            Json::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
            Json::Raw(s) => out.push_str(s),
        }
    }
    out.push('}');
}

fn write_json_string(out: &mut String, value: &str) {
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

/// `{"magic_tag":"ss_app_log","header":{…},"_gen_time":ms}` in Kotlin field order.
fn body_json(device: &BTreeMap<String, String>, now: i64, rnd: &[u8; 32]) -> String {
    let brand_key = pick(device, "device_brand");
    let cdid = pick(device, "cdid")
        .map(str::to_string)
        .unwrap_or_else(|| derive_uuid(rnd, "cdid"));
    let openudid = pick(device, "openudid")
        .map(str::to_string)
        .unwrap_or_else(|| derive_openudid(rnd));
    let clientudid = derive_uuid(rnd, "clientudid");
    let req_id = derive_uuid(rnd, "req_id");
    let resolution = pick(device, "resolution")
        .unwrap_or("1440x2560")
        .replace('*', "x");
    let reg_version_code = pick_int(device, "reg_version_code", 73932);
    let reg_version_name = pick(device, "reg_version_name").unwrap_or("7.3.9.32");

    let mut header = String::new();
    write_json_object(
        &mut header,
        &[
            ("display_name", Json::Str("红果免费短剧")),
            ("update_version_code", Json::Num(reg_version_code)),
            ("manifest_version_code", Json::Num(reg_version_code)),
            ("app_version_minor", Json::Str(reg_version_name)),
            ("aid", Json::Num(8662)),
            ("channel", Json::Str(pick(device, "channel").unwrap_or("69310258a"))),
            ("package", Json::Str("com.phoenix.read")),
            ("app_version", Json::Str(reg_version_name)),
            ("version_code", Json::Num(reg_version_code)),
            ("sdk_version", Json::Str("3.7.0-rc.34-fanqie-xiaoshuo")),
            ("sdk_target_version", Json::Num(29)),
            ("git_hash", Json::Str("3a88f4e")),
            ("os", Json::Str("Android")),
            (
                "os_version",
                Json::Str(pick(device, "os_version").unwrap_or("12")),
            ),
            ("os_api", Json::Num(pick_int(device, "os_api", 32))),
            (
                "device_model",
                Json::Str(pick(device, "device_type").unwrap_or("AOSP on Intel Platform")),
            ),
            ("device_brand", Json::Str(brand_key.unwrap_or("SAMSUNG"))),
            (
                "device_manufacturer",
                Json::Str(
                    pick(device, "device_manufacturer")
                        .or(brand_key)
                        .unwrap_or("Intel"),
                ),
            ),
            (
                "cpu_abi",
                Json::Str(pick(device, "host_abi").unwrap_or("arm64-v8a")),
            ),
            ("release_build", Json::Str("b5e187f")),
            ("density_dpi", Json::Num(pick_int(device, "dpi", 360))),
            ("display_density", Json::Str("mdpi")),
            ("resolution", Json::Str(&resolution)),
            ("language", Json::Str("zh")),
            ("timezone", Json::Num(8)),
            ("access", Json::Str("wifi")),
            ("not_request_sender", Json::Num(0)),
            ("carrier", Json::Str("CHINA MOBILE")),
            ("mcc_mnc", Json::Str("46000")),
            ("rom", Json::Str("eng.root.20231116.160340")),
            (
                "rom_version",
                Json::Str(pick(device, "rom_version").unwrap_or("W528JS release-keys")),
            ),
            ("cdid", Json::Str(&cdid)),
            ("sig_hash", Json::Str("56a962410c494bbaf0b58dba20cae56f")),
            ("openudid", Json::Str(&openudid)),
            ("clientudid", Json::Str(&clientudid)),
            ("ipv6_list", Json::Raw("[]")),
            ("region", Json::Str("CN")),
            ("tz_name", Json::Str("Asia/Shanghai")),
            ("tz_offset", Json::Num(28800)),
            ("sim_region", Json::Str("cn")),
            ("sim_serial_number", Json::Raw("[]")),
            ("oaid_may_support", Json::Bool(false)),
            ("req_id", Json::Str(&req_id)),
            ("device_platform", Json::Str("android")),
            (
                "custom",
                Json::Raw(&format!(
                    "{{\"account_region_src\":\"fallback\",\"host_bit\":64,\"account_region\":\"cn\",\"dragon_device_type\":\"{}\"}}",
                    escape(pick(device, "dragon_device_type").unwrap_or("pad"))
                )),
            ),
            ("pre_installed_channel", Json::Str("")),
            ("apk_first_install_time", Json::Num(now)),
            ("is_system_app", Json::Num(0)),
            ("sdk_flavor", Json::Str("china")),
            ("guest_mode", Json::Num(0)),
        ],
    );

    let mut out = String::with_capacity(header.len() + 64);
    out.push_str("{\"magic_tag\":\"ss_app_log\",\"header\":");
    out.push_str(&header);
    out.push_str(",\"_gen_time\":");
    out.push_str(&now.to_string());
    out.push('}');
    out
}

fn escape(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    write_json_string(&mut out, value);
    out[1..out.len() - 1].to_string()
}

fn pick<'a>(device: &'a BTreeMap<String, String>, key: &str) -> Option<&'a str> {
    device
        .get(key)
        .map(String::as_str)
        .filter(|v| !v.trim().is_empty())
}

fn pick_int(device: &BTreeMap<String, String>, key: &str, fallback: i64) -> i64 {
    pick(device, key)
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(fallback)
}

/// Parse the registration reply (`DeviceRegister.parse`). `device_id`/`install_id`
/// may be numbers or strings; all-zero means the server rejected the request.
pub fn parse(text: &str, set_cookies: &[String]) -> Option<Registered> {
    let value: serde_json::Value = serde_json::from_str(text.trim()).ok()?;
    let device_id = first_id(&value, &["device_id_str", "device_id"]);
    let install_id = first_id(&value, &["install_id_str", "install_id"]);
    if device_id.is_empty() || install_id.is_empty() || device_id == "0" || install_id == "0" {
        return None;
    }

    let mut cookies = Vec::new();
    for header in set_cookies {
        if let Some(pair) = header.split(';').next() {
            let pair = pair.trim();
            if let Some(eq) = pair.find('=') {
                let name = pair[..eq].trim();
                let cookie_value = pair[eq + 1..].trim();
                if !name.is_empty() && !cookie_value.is_empty() {
                    cookies.push((name.to_string(), cookie_value.to_string()));
                }
            }
        }
    }

    Some(Registered {
        device_id,
        install_id,
        device_token: value
            .get("device_token")
            .and_then(scalar_text)
            .unwrap_or_default(),
        new_user: value.get("new_user").and_then(scalar_int).unwrap_or(0) == 1,
        cookies,
        session_token: String::new(),
        session_token_expires_epoch_ms: 0,
    })
}

/// Kotlin `opt("device_id_str")?.toString()?.takeIf { it.isNotBlank() } ?: opt("device_id")`.
fn first_id(value: &serde_json::Value, keys: &[&str]) -> String {
    for key in keys {
        if let Some(text) = value.get(*key).and_then(scalar_text) {
            if !text.trim().is_empty() {
                return text;
            }
        }
    }
    String::new()
}

fn scalar_text(value: &serde_json::Value) -> Option<String> {
    match value {
        serde_json::Value::String(s) => Some(s.clone()),
        serde_json::Value::Number(n) => Some(n.to_string()),
        serde_json::Value::Bool(b) => Some(b.to_string()),
        _ => None,
    }
}

fn scalar_int(value: &serde_json::Value) -> Option<i64> {
    match value {
        serde_json::Value::Number(n) => n.as_i64(),
        serde_json::Value::String(s) => s.trim().parse().ok(),
        serde_json::Value::Bool(b) => Some(i64::from(*b)),
        _ => None,
    }
}

/// Normalise a URL for downstream use: trim surrounding whitespace only.
pub fn clean_url(raw: &str) -> String {
    raw.trim().to_string()
}

/// Numeric-id shaped reply (kept for callers that only have the two ids).
pub fn parse_numeric(body: &str) -> Option<Registered> {
    parse(body, &[])
}
