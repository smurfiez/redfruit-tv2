// SPDX-License-Identifier: GPL-3.0-only
// Anonymous device identity: registration payload/crypto/response parsing.
// Port of DeviceRegister.kt (hongguoTV commit 101dc55; adapted from
// charlie901208/HGTV feat/phone-login). GPL-3.0-only.

use crate::crypto::{hex_decode, hex_encode_upper, md5};
use aes::cipher::block_padding::NoPadding;
use aes::cipher::{BlockEncryptMut, KeyIvInit};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use sha2::{Digest, Sha512};

type CbcEnc = cbc::Encryptor<aes::Aes128>;

pub const HOST: &str = "https://log5-applog-lf.fqnovel.com";
pub const PATH: &str = "/service/2/device_register/";
pub const QUERY: &str =
    "?tt_data=a&cronet_version=8d40f833_2026-03-03&ttnet_version=4.2.243.31-douyin&use_store_region_cookie=1";
const MAGIC: [u8; 6] = [0x74, 0x63, 0x05, 0x10, 0x00, 0x00];
const KDF_SALT_HEX: &str = "4dd4c2e6b83162090e52b3c7a6733ba41cb2462b829ab58a196b39db57177524f49baf7f08e8d68d26a72e37c1a95a2f1f05a51892aef2949732b62a38aadd58";

#[derive(Clone, Debug)]
pub struct Registered {
    pub device_id: String,
    pub install_id: String,
    pub device_token: String,
    pub new_user: bool,
    pub cookies: Vec<(String, String)>,
}

fn sha512(d: &[u8]) -> [u8; 64] {
    let mut h = Sha512::new();
    h.update(d);
    h.finalize().into()
}

/// ttEncrypt: `MAGIC || rnd[32] || AES-128-CBC(derived, PKCS7(SHA512(data)||data))`.
pub fn tt_encrypt(data: &[u8], rnd: &[u8; 32]) -> Vec<u8> {
    let derived = sha512(&[sha512(rnd).to_vec(), hex_decode(KDF_SALT_HEX)].concat());
    let body = [sha512(data).to_vec(), data.to_vec()].concat();
    let mut buf = body.clone();
    buf.resize(buf.len() + 16 - buf.len() % 16, 0);
    let msg_len = buf.len();
    let ct = CbcEnc::new((&derived[..16]).into(), (&derived[16..32]).into())
        .encrypt_padded_mut::<NoPadding>(&mut buf, msg_len)
        .unwrap()
        .to_vec();
    let mut out = MAGIC.to_vec();
    out.extend_from_slice(rnd);
    out.extend_from_slice(&ct);
    out
}

fn gz(data: &[u8]) -> Vec<u8> {
    use flate2::write::GzEncoder;
    use flate2::Compression;
    use std::io::Write;
    let mut e = GzEncoder::new(Vec::new(), Compression::default());
    e.write_all(data).unwrap();
    e.finish().unwrap()
}

fn dev<'a>(device: &'a BTreeMap<String, String>, k: &str, fb: &str) -> String {
    device.get(k).filter(|s| !s.is_empty()).cloned().unwrap_or_else(|| fb.to_string())
}

/// Build `ttEncrypt(gzip(JSON))`. `rnd` injected for determinism.
pub fn payload(device: &BTreeMap<String, String>, now: i64, rnd: &[u8; 32]) -> Vec<u8> {
    let header = json!({
        "display_name": "红果免费短剧",
        "update_version_code": 73932,
        "manifest_version_code": 73932,
        "app_version_minor": "7.3.9.32",
        "aid": 8662,
        "channel": dev(device, "channel", "69310258a"),
        "package": "com.phoenix.read",
        "app_version": "7.3.9.32",
        "version_code": 73932,
        "sdk_version": "3.7.0-rc.34-fanqie-xiaoshuo",
        "sdk_target_version": 29,
        "git_hash": "3a88f4e",
        "os": "Android",
        "os_version": dev(device, "os_version", "12"),
        "os_api": dev(device, "os_api", "32").parse::<i64>().unwrap_or(32),
        "device_model": dev(device, "device_type", "AOSP on Intel Platform"),
        "device_brand": dev(device, "device_brand", "SAMSUNG"),
        "device_manufacturer": dev(device, "device_brand", "Intel"),
        "cpu_abi": dev(device, "host_abi", "arm64-v8a"),
        "release_build": "b5e187f",
        "density_dpi": dev(device, "dpi", "360").parse::<i64>().unwrap_or(360),
        "display_density": "mdpi",
        "resolution": dev(device, "resolution", "1440x2560").replace('*', "x"),
        "language": "zh",
        "timezone": 8,
        "access": "wifi",
        "not_request_sender": 0,
        "carrier": "CHINA MOBILE",
        "mcc_mnc": "46000",
        "rom": "eng.root.20231116.160340",
        "rom_version": dev(device, "rom_version", "W528JS release-keys"),
        "cdid": dev(device, "cdid", "00000000-0000-0000-0000-000000000000"),
        "sig_hash": "56a962410c494bbaf0b58dba20cae56f",
        "openudid": dev(device, "openudid", "0000000000000000"),
        "clientudid": dev(device, "clientudid", "00000000-0000-0000-0000-000000000000"),
        "ipv6_list": [],
        "region": "CN",
        "tz_name": "Asia/Shanghai",
        "tz_offset": 28800,
        "sim_region": "cn",
        "sim_serial_number": [],
        "oaid_may_support": false,
        "req_id": dev(device, "req_id", "00000000-0000-0000-0000-000000000000"),
        "device_platform": "android",
        "custom": {
            "account_region_src": "fallback",
            "host_bit": 64,
            "account_region": "cn",
            "dragon_device_type": dev(device, "dragon_device_type", "pad"),
        },
        "pre_installed_channel": "",
        "apk_first_install_time": now,
        "is_system_app": 0,
        "sdk_flavor": "china",
        "guest_mode": 0,
    });
    let doc = json!({ "magic_tag": "ss_app_log", "header": header, "_gen_time": now });
    tt_encrypt(&gz(doc.to_string().as_bytes()), rnd)
}

/// Registration headers (deliberately NO signature headers).
pub fn headers(body: &[u8], device: &BTreeMap<String, String>, now: i64) -> Vec<(String, String)> {
    let ua = device.get("user_agent").filter(|s| !s.is_empty()).cloned().unwrap_or_else(|| crate::crypto::APP_UA.to_string());
    vec![
        ("User-Agent".into(), ua),
        ("Content-Type".into(), "application/octet-stream;tt-data=a".into()),
        ("log-encode-type".into(), "gzip".into()),
        ("x-ss-dp".into(), "8662".into()),
        ("x-ss-req-ticket".into(), now.to_string()),
        ("x-vc-bdturing-sdk-version".into(), "4.0.3.cn".into()),
        ("lc".into(), "101".into()),
        ("sdk-version".into(), "2".into()),
        ("passport-sdk-version".into(), "5051452".into()),
        ("x-neptune".into(), "-8|50:51:59:30:40:47:49:39".into()),
        ("x-ss-stub".into(), hex_encode_upper(&md5(body))),
    ]
}

pub fn url() -> String {
    format!("{HOST}{PATH}{QUERY}")
}

/// Parse a registration response. Returns None when the server rejected it (id all-zero/blank).
pub fn parse(body: &str, set_cookies: &[String]) -> Option<Registered> {
    let v: Value = serde_json::from_str(body).ok()?;
    let device = v
        .get("device_id_str")
        .and_then(|x| x.as_str())
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .or_else(|| v.get("device_id").map(|x| x.to_string().trim_matches('"').to_string()))
        .unwrap_or_default();
    let install = v
        .get("install_id_str")
        .and_then(|x| x.as_str())
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .or_else(|| v.get("install_id").map(|x| x.to_string().trim_matches('"').to_string()))
        .unwrap_or_default();
    if device.is_empty() || install.is_empty() || device == "0" || install == "0" {
        return None;
    }
    let mut cookies = Vec::new();
    for header in set_cookies {
        if let Some(pair) = header.split(';').next() {
            let pair = pair.trim();
            if let Some(eq) = pair.find('=') {
                let name = pair[..eq].trim();
                let value = pair[eq + 1..].trim();
                if !name.is_empty() && !value.is_empty() {
                    cookies.push((name.to_string(), value.to_string()));
                }
            }
        }
    }
    Some(Registered {
        device_id: device,
        install_id: install,
        device_token: v.get("device_token").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        new_user: v.get("new_user").and_then(|x| x.as_i64()).unwrap_or(0) == 1,
        cookies,
    })
}

/// Kotlin `cleanUrl` (ContentRepository.kt:51).
pub fn clean_url(s: &str) -> String {
    s.replace("\\/", "/")
        .replace("\\u002F", "/")
        .replace("\\u0026", "&")
        .replace("&amp;", "&")
}

pub fn valid_id(s: &str) -> bool {
    let b = s.as_bytes();
    !b.is_empty() && b.len() <= 30 && b[0].is_ascii_digit() && b[0] != b'0' && b.iter().all(|c| c.is_ascii_digit())
}

/// Cookie header string for the registered identity (install_id/ttreq/store-region...).
pub fn cookie_header(reg: &Registered) -> String {
    reg.cookies
        .iter()
        .filter(|(k, _)| matches!(k.as_str(), "install_id" | "ttreq" | "store-region" | "store-region-src"))
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join("; ")
}