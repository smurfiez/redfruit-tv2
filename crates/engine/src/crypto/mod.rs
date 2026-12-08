// SPDX-License-Identifier: GPL-3.0-only
// Cryptographic signing suite — pure-Rust port of hongguoTV commit 101dc55.
//
// This module is a byte-for-byte port of:
//   - Signer.kt        (V5 Medusa/Helios/Khronos + V3 Medusa/Helios/Gorgon)
//   - V5Constants.kt   (v04.10.03 wire constants)
//   - VendorConstants.kt (device map, sboxes, hash table, UAs)
//   - AesV3.kt         (protocol-specific AES-shaped carrier cipher)
//   - PlayerSignature.kt (7.3.5.32 Gorgon/Argus/Ladon single-video signer)
//   - CommentSignature.kt (comment protocol signer)
// All 6 golden JSON fixture suites must pass byte-for-byte.

pub mod aes_v3;
pub mod comment_signature;
pub mod field13;
pub mod media_crypto;
pub mod player_signature;
pub mod signer_v3;
pub mod signer_v5;
pub mod sm3;

use std::cell::RefCell;
use std::fmt::Write as _;

// ---------------------------------------------------------------------------
// Byte / encoding helpers (port of Bytes.kt)
// ---------------------------------------------------------------------------

pub fn hex_decode(s: &str) -> Vec<u8> {
    let b = s.as_bytes();
    assert!(b.len().is_multiple_of(2), "hex length must be even");
    let mut out = Vec::with_capacity(b.len() / 2);
    let mut i = 0;
    while i < b.len() {
        let hi = (b[i] as char).to_digit(16).expect("hex digit");
        let lo = (b[i + 1] as char).to_digit(16).expect("hex digit");
        out.push((hi * 16 + lo) as u8);
        i += 2;
    }
    out
}

const HEX_LOWER: &[u8; 16] = b"0123456789abcdef";
const HEX_UPPER: &[u8; 16] = b"0123456789ABCDEF";

fn hex_encode_with(bytes: &[u8], table: &[u8; 16]) -> String {
    let mut s = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        s.push(table[(b >> 4) as usize] as char);
        s.push(table[(b & 0x0f) as usize] as char);
    }
    s
}

pub fn hex_encode(bytes: &[u8]) -> String {
    hex_encode_with(bytes, HEX_LOWER)
}

pub fn hex_encode_upper(bytes: &[u8]) -> String {
    hex_encode_with(bytes, HEX_UPPER)
}

pub fn b64_encode(bytes: &[u8]) -> String {
    use base64::Engine;
    base64::engine::general_purpose::STANDARD.encode(bytes)
}

/// Kotlin `decode64`: normalize url-safe alphabet, pad, standard decode.
pub fn b64_decode(s: &str) -> Vec<u8> {
    use base64::Engine;
    let normalized: String = s
        .chars()
        .map(|c| {
            if c == '-' {
                '+'
            } else if c == '_' {
                '/'
            } else {
                c
            }
        })
        .collect();
    assert!(normalized.len() % 4 != 1, "Invalid Base64 length");
    let padded = match normalized.len() % 4 {
        0 => normalized,
        r => {
            let mut n = normalized;
            for _ in 0..(4 - r) {
                n.push('=');
            }
            n
        }
    };
    base64::engine::general_purpose::STANDARD
        .decode(padded.as_bytes())
        .expect("base64 decode")
}

pub fn le32(n: i32) -> [u8; 4] {
    n.to_le_bytes()
}
pub fn be32(n: i32) -> [u8; 4] {
    n.to_be_bytes()
}
pub fn le64(n: i64) -> [u8; 8] {
    n.to_le_bytes()
}

pub fn i32_at(b: &[u8], at: usize, little: bool) -> i32 {
    let s = &b[at..at + 4];
    let arr = [s[0], s[1], s[2], s[3]];
    if little {
        i32::from_le_bytes(arr)
    } else {
        i32::from_be_bytes(arr)
    }
}

pub fn i64_at(b: &[u8], at: usize, little: bool) -> i64 {
    let s = &b[at..at + 8];
    let arr = [s[0], s[1], s[2], s[3], s[4], s[5], s[6], s[7]];
    if little {
        i64::from_le_bytes(arr)
    } else {
        i64::from_be_bytes(arr)
    }
}

pub fn xor_bytes(a: &[u8], b: &[u8]) -> Vec<u8> {
    a.iter()
        .enumerate()
        .map(|(i, x)| x ^ b[i % b.len()])
        .collect()
}

pub fn md5(data: &[u8]) -> [u8; 16] {
    use md5::{Digest, Md5};
    let mut h = Md5::new();
    h.update(data);
    h.finalize().into()
}

pub fn sm3(data: &[u8]) -> [u8; 32] {
    sm3::hash(data)
}

pub fn rol(v: i32, n: u32) -> i32 {
    v.rotate_left(n & 31)
}
pub fn ror(v: i32, n: u32) -> i32 {
    v.rotate_right(n & 31)
}

fn bit_reverse8(v: u8) -> u8 {
    let mut x = v;
    let mut r = 0u8;
    for _ in 0..8 {
        r = (r << 1) | (x & 1);
        x >>= 1;
    }
    r
}

// ---------------------------------------------------------------------------
// Vendor constants (VendorConstants.kt / V5Constants.kt)
// ---------------------------------------------------------------------------

pub const VIDEO_UA: &str = "com.phoenix.read/71332 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3; Cronet/TTNetVersion:04657795 2026-01-23 QuicVersion:c67e9834 2025-09-08)";
pub const APP_UA: &str =
    "com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)";
pub const PLAYER_UA: &str = "com.phoenix.read/71532 (Linux; U; Android 9; SM-N9860; Build/PQ3A.190705.10241111;tt-ok/3.12.13.20)";

pub const V5_MAGIC_HEX: &str = "2d4b4fca49750d433fb5ae2c226dcc56";
pub const V5_LICENSE: &str = "646637794";
/// Wire field 21 in the Medusa V5 message. Upstream `0.16.30` signs playback
/// with `369` (`tt_agw` rejects the older `312`); the historical `312` value
/// stays reachable through `Signer::with_v5_field21` for the pre-PR#122
/// golden fixture.
pub const V5_FIELD21: i64 = 369;
pub const V5_SIGNKEY_HEX: &str = "b23c2a470a20d105dc3f8c4438f8272ed46d6c89ffdcdedd5108698d26e9489d";

const V5_SBOX_HEX: &str = concat!(
    "53290fe9e51f316f90f74a7e034d367784ab49237cd0135cdc632c322fd3be0e2624a417ecd9151a7ff64f60730a87f9445ec6ada2f865d22b696c4188f24c0d",
    "f37b75510b939f6bc2fe6883e68bc8c722181ba0bdb08c9871b50c9a16b46eea8eed20ba4b8a14e0fcf1468dbbef05a93e5a9d7dcf06898635c1fd99f5de287a",
    "80c594daaab19b6279fbd75070cb52eb2555c456e39e7839853874e2f0013ac0b64742d8ca10e4b79c955de8b843ce4ed464a6a72ed508091c92e7b3eedd1e1d",
    "d12afac321618fa3d65f9167c982f43d66a53c6a1997585b346dbf9672ff37cdbc073b2dae11453304df00815476b2a13fccdb30b957a8acafe1274002485912",
    "38922563e36406d37a24100b7902a028044e218453c2a399199c9d13dc40c55ba67e502273850ebdc1a2e2188b8f2d9e3cb909b8c46a2a9f4a6dd93007eafa65",
    "b7b3a881aa908cc74f0ad76bbbb58617c37012ca05a469fd44e62eecf1e4272ce860c0ae5eadf99b20d8f0234174006f3f110d7657d01645d4eff8f71471cbfe",
    "1cb2f52648727bf3c9de55153e031b4d61757db63dbf7782eeafe9018a8891362fb14759ac32bab03b349aeb5a377c5156be4c8dfbe13a684bda39cf836697c8",
    "94545fe0f2491acea9fc6252f4ff1e0fe72bd2df6e67a7f635e5bcc6d1a5dd951d89960887a18eb40c785cdb1f80ed42299333ab98cdd67f316cd54346585dcc",
    "d759fb722789b08807cc0fda293f7e5e1819bb0353517020b31d3d00374952bea2c421e862040a9ec892a05b266b7a0d0cc316f483b81af39715657ffe32ad8d",
    "e0c13077646035236ee5363e5f900e9a7cf850a81cd9960b6df73317226f99eaa6fff15cec34acb98246639b918ab2851466a7cdfc4ad1b52c2ae95a58d3734e",
    "47ddd5b7560193f644ef9c408b7dee39b4d6aabf4de761e3252d4c7ba3843187745d55e6a5db05d42b45caed43c0c5d0b64bfa9d94a4a9d8f2f0e1a108dcfd28",
    "8fd2bc1fc7bd675412138169cb09249875ba3b68cfb11180afae104fc9789571c6dfce02413886796ae21e3c488cc21b9f423a066c2eabf98e2fdeeb5776e4f5",
    "d09a515ba58cbbab3e37b09fd4f6d9244df80512e84cd7956be301cf64f1429d58577cc241f3a2c655144f81aaf95a4e108da894b38970561ae9002619fbbac9",
    "1fa922ed202bfc62cb08e0de2a7f3631435f8b47c8a3c563b4db4071ce74c46da6fa696a9e282d1e825d663b93bfd56c48dce1884bb10fccea063929f746443f",
    "d830a4232e53da21a1f2d1bdfebc3a02c10a1b8ad31d04fd616590d272ac737e98eb33af60528716bee78ec0ee8699031177277d9cff32542c67caf5f4459168",
    "1335ae0e178f3409a7803db83892dde5b9b7f0c750e24aef077badd678a09b850b84ec1597e4963cb5e675df1c0d6fb618496ecd76c35c798325590c2fb27a5e",
);

const VENDOR_SBOX_B64: &str = "+n0Ia5xZs0sEXznQOEqRmQBnpiCf9U2Ccybu3xhmgzOAAxn72f6uqqmwUsYL83klTni0NqxdGieeiNu9PGPsSRXBMB/cuFbUbM3KCUPINaPvHvSW0vwOcnuUhNHqRVpiAj/TEoE0K91+5ijypUYTATsh9mE3KSoN7Yyvv51cuyR2D3XkU4nhmI2xmmVwT1RMWKtub4sjxAcRDLrPoKSO2AU9FLLadMPX577Wf95IFj6FkKFVt3dCIsmGUC4X+WQxLJvxbRxEaOPpqJOXyzJX6+Vxaq3AzMfF/WAdoi1Hp+JRaV56zgpBtpWP97mH4DoGEIq1+FvV8LyS/3wvwugbQOwb2r26mJEMsiuDQTRn+wrYdrVGBVlhI3WQhyrjUBVMrLF5667llUcEaPCGPVGLD8qO5LlO8hKCvA7V9+8oJc9bXelqVQLhM76T5/WtnT45JKji+hdX0HoNCDDWuKON/QeaxB5uImSX0h2wv0VmP2zd2yeApxHcpsVS+MC2yFwAc2B7oBkTqsk1SEvTpM2fmfMQREBUfin0Bh+iq6EvPPavhWI2IX9e3yAas7Tm/3KEj2UmlFp36kN4x0rMLBRrxuh0U/zUHM4xcAMYjJY4MonxOl/X+alpt2M3WMI7w3HLnpIBigtNiJu7T21v4P6lSd5WFgntnMEt7oF92XzRLkJbTcGmXepE/UVOG6E/0YnhfS+q26utWcuxzpooyeD2cDlK1/8w9d28VzsRjbLuALbmGlp8+d7EzS6Au7lMpZ+ECMZvQmzwJ+eLOpxR+2chdUExp8ogQyq3v9l68rX4jCwjg0+PYKAEEzcU4wHFY2ZcdIHfWL1okD3SszT0GZMyKdZJrg1L2AeerB4tC0C4crp2EHGo5FYdSP7lwkeR2ocmnR+Ia8CYviUJlzOjhRZef9xuVOn3qcjow3fQgivsAmKKkg4+sA8F8/GWeDiGNhg8JM8KtFPMYWWkx5TVFX5t73kiNRJqjlIGVXtGZFCV4gzt0xcDopuZ6xz8r9Rzafpf9ywev8jh8592gHFIqpStZPuJxmDDMrNN0uBE3V+oscdoIzTJbRJ/t+sVvqnReJOgDJKk10fjisJwqyZBmnmn2BSFj8BvVtCMEbkuPOKdzw7eA11GPs04Qw8zWtkaZWwiO/wwpojqN6K0jY5RnNZA7vn4hPSul+nKCkVnVwQvg1zVxcSCtqORmB9KrJaBbssbCQivGJVJfVTt+hYxOtq4ZvWl8f4QAQZ0zGPffCgl9s6yT4vlvIdpu4YhBwA25wtQWZsc6GJYGWHyvSdeuh3mmUI9DSq13Fsp8C1MU3tqc04/df9LoTUXVXI5INOw/e8C7Hd+5CvbkMEFnnrUUmskEw==";

pub fn v5_sbox() -> Vec<u8> {
    hex_decode(V5_SBOX_HEX)
}

pub fn vendor_sbox() -> Vec<u8> {
    b64_decode(VENDOR_SBOX_B64)
}

/// The static device map (VendorConstants.device), preserving insertion order.
pub fn vendor_device() -> Vec<(String, String)> {
    [
        ("iid", "1905892595382586"),
        ("device_id", "1905892595378490"),
        ("ac", "wifi"),
        ("channel", "update_64"),
        ("aid", "8662"),
        ("app_name", "novelread"),
        ("version_code", "71332"),
        ("version_name", "7.1.3.32"),
        ("device_platform", "android"),
        ("os", "android"),
        ("ssmix", "a"),
        ("device_type", "25053RT47C"),
        ("device_brand", "Redmi"),
        ("language", "zh"),
        ("os_api", "36"),
        ("os_version", "16"),
        ("manifest_version_code", "71332"),
        ("resolution", "1280*2772"),
        ("dpi", "520"),
        ("update_version_code", "71332"),
        ("host_abi", "arm64-v8a"),
        ("dragon_device_type", "phone"),
        ("pv_player", "71332"),
        ("compliance_status", "0"),
        ("need_personal_recommend", "1"),
        ("player_so_load", "1"),
        ("is_android_pad_screen", "0"),
    ]
    .iter()
    .map(|(k, v)| (k.to_string(), v.to_string()))
    .collect()
}

pub const HASH_TABLE: [u32; 64] = [
    0xebb6_4faf,
    0x07aa_dcc2,
    0xcf31_87bf,
    0xe011_38ff,
    0x6d0b_fcff,
    0x5a30_a3be,
    0xb41a_d638,
    0x3418_0eb8,
    0xf233_eb6f,
    0xb1a5_84cc,
    0xccc3_0dc7,
    0x47d1_db51,
    0xd556_53de,
    0x70a8_4fa1,
    0x5747_3c12,
    0xf76f_0288,
    0x2c07_7f0a,
    0xda0d_cad0,
    0xfbb8_6f6c,
    0xfdc4_cf00,
    0x688a_020d,
    0xe676_c6a6,
    0x8cd6_338b,
    0x1a3c_8d0e,
    0xcce8_b06b,
    0x6ad0_ed0b,
    0xa052_2717,
    0xdc71_ac83,
    0x2285_db71,
    0xd5b4_dda6,
    0x736f_8650,
    0x6560_306c,
    0x617c_e2a6,
    0xe423_417e,
    0x0a40_e143,
    0x544e_4032,
    0x88df_fb2a,
    0x716c_1ae0,
    0x4c46_7a88,
    0x05b2_3bb3,
    0xe1d0_b866,
    0xbaa3_dcb8,
    0xae33_74d3,
    0xc338_1a50,
    0x1702_f75b,
    0xfe6d_a368,
    0xf0b4_cf48,
    0x4e0f_fbb8,
    0x72aa_d10d,
    0x26c5_3a3d,
    0xf2bc_e0f6,
    0xb455_7581,
    0x4a25_7fdd,
    0x8c31_82a2,
    0xab0b_3b86,
    0x3d5d_fb14,
    0x4f10_3634,
    0xd37b_52d7,
    0x444e_ff16,
    0xeb0a_33d1,
    0x6ca8_6f6e,
    0x0028_4ba7,
    0x0838_7cfa,
    0x5fb3_7586,
];

// ---------------------------------------------------------------------------
// Protobuf encoder (Signer.kt `proto`/`varint`)
// ---------------------------------------------------------------------------

#[derive(Clone, Debug)]
pub enum PVal {
    SInt(i64),
    Float(f32),
    Bytes(Vec<u8>),
    Str(String),
}

#[derive(Clone, Debug)]
pub struct PField {
    pub tag: i32,
    pub value: PVal,
}

fn p_s(tag: i32, v: i64) -> PField {
    PField {
        tag,
        value: PVal::SInt(v),
    }
}
fn p_str(tag: i32, v: &str) -> PField {
    PField {
        tag,
        value: PVal::Str(v.to_string()),
    }
}
fn p_bytes(tag: i32, v: Vec<u8>) -> PField {
    PField {
        tag,
        value: PVal::Bytes(v),
    }
}

fn varint(mut n: u64, out: &mut Vec<u8>) {
    while n > 127 {
        out.push(((n & 127) | 128) as u8);
        n >>= 7;
    }
    out.push(n as u8);
}

pub fn proto(fields: &[PField]) -> Vec<u8> {
    let mut out = Vec::new();
    for f in fields {
        match &f.value {
            PVal::SInt(n) => {
                let n = *n;
                varint((f.tag as u64) << 3, &mut out);
                let z = if n < 0 { -n * 2 - 1 } else { n * 2 } as u64;
                varint(z, &mut out);
            }
            PVal::Float(v) => {
                varint(((f.tag as u64) << 3) | 5, &mut out);
                out.extend_from_slice(&v.to_le_bytes());
            }
            PVal::Bytes(b) => {
                if !b.is_empty() {
                    varint(((f.tag as u64) << 3) | 2, &mut out);
                    varint(b.len() as u64, &mut out);
                    out.extend_from_slice(b);
                }
            }
            PVal::Str(s) => {
                let b = s.as_bytes();
                if !b.is_empty() {
                    varint(((f.tag as u64) << 3) | 2, &mut out);
                    varint(b.len() as u64, &mut out);
                    out.extend_from_slice(b);
                }
            }
        }
    }
    out
}

// ---------------------------------------------------------------------------
// Signer core (full port of Signer.kt)
// ---------------------------------------------------------------------------

pub type DeviceMap = Vec<(String, String)>;

fn dev_get<'a>(m: &'a DeviceMap, key: &str) -> Option<&'a str> {
    m.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str())
}

pub struct Signer {
    clock: Box<dyn Fn() -> i64>,
    device: DeviceMap,
    random: RefCell<Box<dyn FnMut() -> f64>>,
    process_nonce: String,
    mobile_v5: bool,
    process_started: i64,
    device_token: String,
    /// Pre-PR#122 `v04.10.03` Medusa envelope shape (Kotlin `Signer.kt`
    /// `medusaV5`, commit 101dc55; `SIGNING_V5.md` "Medusa device envelope
    /// completeness", 2026-11-25). The reviewed envelope uses 36 populated
    /// `env.device` fields and the 25-character `f16`/`f5` process token; the
    /// earlier wire shape used 14 `env.device` fields, the bare process nonce
    /// and no `f16`. Upstream `0.16.30` signs both shapes with eight zero
    /// flag bytes and field 21 = 369.
    legacy_envelope: bool,
    /// Wire field 21 override (`V5_FIELD21` by default); the historical
    /// `312` golden fixture reseals with `312`.
    v5_field21: i64,
}

impl Signer {
    pub fn new(
        clock: Box<dyn Fn() -> i64>,
        device: DeviceMap,
        random: Box<dyn FnMut() -> f64>,
        process_nonce: String,
        mobile_v5: bool,
    ) -> Self {
        let process_started = clock();
        let device_token = if process_nonce.len() == 25 && process_nonce.starts_with('A') {
            process_nonce.clone()
        } else {
            let mut s = String::from("A");
            s.push_str(&process_nonce);
            while s.len() < 25 {
                s.push('A');
            }
            s.truncate(25);
            s
        };
        Self {
            clock,
            device,
            random: RefCell::new(random),
            process_nonce,
            mobile_v5,
            process_started,
            device_token,
            legacy_envelope: false,
            v5_field21: V5_FIELD21,
        }
    }

    /// Selects the pre-PR#122 `medusaV5` envelope shape (14 `env.device`
    /// fields, bare process nonce, no `f16`/`f19`). Used by the
    /// `signing-v5-playback-312.json` wire oracle.
    pub fn with_legacy_envelope(mut self) -> Self {
        self.legacy_envelope = true;
        self
    }

    /// Overrides the wire field 21 value. Production signs with `V5_FIELD21`
    /// (369, upstream `0.16.30`); the historical `312` golden fixture uses
    /// `312` to stay byte-for-byte reproducible.
    pub fn with_v5_field21(mut self, value: i64) -> Self {
        self.v5_field21 = value;
        self
    }

    fn rand(&self) -> i32 {
        let r = (self.random.borrow_mut())();
        (r * 4294967296.0) as i64 as i32
    }

    fn rand_f64(&self) -> f64 {
        (self.random.borrow_mut())()
    }

    fn unsigned(v: i32) -> i64 {
        (v as i64) & 0xffff_ffff
    }

    // getIv / iv / branch ---------------------------------------------------

    fn get_iv(mut value: u32, data: &[u8]) -> u32 {
        for (i, &b) in data.iter().enumerate() {
            value = if i & 1 == 0 {
                (value >> 4) ^ value ^ (value << 6) ^ b as u32
            } else {
                !((value >> 7) ^ value ^ (b as u32 | (value << 12)))
            };
        }
        value
    }

    fn iv(query: &[u8], body: &[u8], ts: i32) -> u32 {
        let a = Self::get_iv(0x2023_0928, query);
        let b = Self::get_iv(a, body);
        Self::get_iv(b, &le32(ts))
    }

    pub fn branch(&self, query: &str, body: Option<&[u8]>, ts: i32) -> i32 {
        self.branch_digest(query.as_bytes(), &body.map(md5).unwrap_or([0u8; 16]), ts)
    }

    /// `branch()` with the caller's precomputed body MD5.
    ///
    /// The signing loops call this once per ticket candidate, so the body digest
    /// (invariant across candidates) is computed once by the caller instead of
    /// once per iteration.
    fn branch_digest(&self, query: &[u8], body_md5: &[u8; 16], ts: i32) -> i32 {
        let q = sm3(query);
        let v = (Self::iv(&q, body_md5, ts) & 15) as i32;
        if self.mobile_v5 {
            if v == 12 {
                0
            } else {
                1
            }
        } else {
            v % 3
        }
    }

    // sumMd5 lives in field13.rs; hashF13 delegates there.

    pub fn hash_f13(&self, query: &[u8], body: &[u8], ts: i32) -> [u8; 20] {
        field13::hash_f13(query, body, ts as u32, self.mobile_v5)
            .expect("hashF13 branch selected by caller")
    }

    // gorgon ----------------------------------------------------------------

    pub fn gorgon(&self, query: &str, body: Option<&[u8]>, ts: i32, random: i32) -> String {
        let mut input = md5(query.as_bytes())[..4].to_vec();
        match body {
            Some(b) => input.extend_from_slice(&md5(b)[..4]),
            None => input.extend_from_slice(&[0u8; 4]),
        }
        input.extend_from_slice(&[0u8; 4]);
        input.extend_from_slice(&le32(67503104));
        input.extend_from_slice(&be32(ts));

        let key: [i32; 8] = [
            0x4a,
            0x40,
            0x16,
            (random >> 8) & 255,
            0x47,
            0x6c,
            1,
            random & 255,
        ];
        let mut s: [i32; 256] = std::array::from_fn(|i| i as i32);
        let mut j = 0i32;
        for i in 0..256 {
            j = (j + s[i] + key[i % 8]) & 255;
            s[i] = s[j as usize];
        }
        j = 0;
        let n = input.len();
        let mut out = vec![0u8; n];
        for k in 0..n {
            let i = k + 1;
            j += s[i];
            let y = s[(j & 255) as usize];
            s[i] = y;
            out[k] = (input[k] as i32 ^ s[((y + y) & 255) as usize]) as u8;
        }
        for i in 0..out.len() {
            let v = out[i] as i32;
            let value = ((v >> 4) | (v << 4)) & 255;
            let next = out[if i + 1 < out.len() { i + 1 } else { 0 }] as i32;
            let reversed = bit_reverse8(((next ^ value) & 255) as u8) as i32;
            out[i] = (reversed ^ 20).wrapping_neg() as u8; // .inv() == !x == -x-1; handled below
            out[i] = (!(reversed ^ 20)) as u8;
        }
        let mut result = hex_decode("8404");
        result.push(random as u8);
        result.push((random >> 8) as u8);
        result.push(0x40);
        result.push(1);
        result.extend_from_slice(&out);
        hex_encode(&result)
    }

    // helios ----------------------------------------------------------------

    pub fn helios(&self, ts: i32) -> String {
        let random = self.rand();
        let mut ascii_in = le32(random).to_vec();
        ascii_in.extend_from_slice(b"8662");
        let ascii = hex_encode(&md5(&ascii_in));
        let ab = ascii.as_bytes();
        let mut words: Vec<i64> = (0..4).map(|i| i64_at(ab, i * 8, true)).collect();
        let mut table: Vec<i64> = vec![words[0]];
        let mut b0 = words.remove(0);
        let mut b8 = words.remove(0);
        for i in 0..34 {
            let mut x8 = (b8.rotate_right(8).wrapping_add(b0)) ^ (i as i64);
            words.push(x8);
            x8 ^= b0.rotate_right(61);
            table.push(x8);
            b0 = x8;
            b8 = words.remove(0);
        }
        let license = if self.mobile_v5 {
            V5_LICENSE
        } else {
            "1588093228"
        };
        let text = format!("{ts}-{license}-8662");
        let tb = text.as_bytes();
        let padding = 16 - tb.len() % 16;
        let mut data = tb.to_vec();
        for _ in 0..padding {
            data.push(padding as u8);
        }
        let mut output = le32(random).to_vec();
        let mut at = 0;
        while at < data.len() {
            let mut a = i64_at(&data, at, true);
            let mut b = i64_at(&data, at + 8, true);
            for entry in table.iter().take(34) {
                b = *entry ^ a.wrapping_add(b.rotate_right(8));
                a = b ^ a.rotate_right(61);
            }
            output.extend_from_slice(&le64(a));
            output.extend_from_slice(&le64(b));
            at += 16;
        }
        b64_encode(&output)
    }

    // deviceProto -----------------------------------------------------------

    fn device_proto(&self, identity: Option<&DeviceMap>) -> Vec<u8> {
        let who = identity.unwrap_or(&self.device);
        let get = |k: &str| dev_get(who, k).unwrap_or("").to_string();
        let fields = vec![
            p_s(1, 1),
            p_s(2, 2),
            p_str(3, "8662"),
            p_str(4, &get("device_id")),
            p_str(5, &self.process_nonce),
            p_str(6, "!noperm!"),
            p_s(7, -888888),
            p_s(8, -888888),
            p_s(9, 3),
            p_s(10, -888888),
            p_str(11, "!notset!"),
            p_str(12, "Asia/Shanghai,8"),
            p_str(13, "zh_CN"),
            p_s(14, 4),
            PField {
                tag: 16,
                value: PVal::Float(0f32),
            },
            PField {
                tag: 17,
                value: PVal::Float(0f32),
            },
            PField {
                tag: 18,
                value: PVal::Float(0f32),
            },
            PField {
                tag: 19,
                value: PVal::Float(0f32),
            },
            PField {
                tag: 20,
                value: PVal::Float(0f32),
            },
            PField {
                tag: 21,
                value: PVal::Float(0f32),
            },
            p_str(22, "16"),
            p_s(23, 41),
            p_s(24, 36),
            p_s(25, self.process_started),
            p_s(26, self.process_started),
            p_s(27, self.process_started),
            p_s(28, self.process_started),
            p_s(29, -1),
            p_str(30, "25053RT47C"),
            p_str(31, "Redmi"),
            p_str(32, "25053RT47C"),
            p_str(33, "25053RT47C"),
            p_str(34, "Xiaomi"),
            p_str(35, "Redmi"),
            p_str(36, "Redmi"),
            p_s(38, 31),
        ];
        proto(&fields)
    }

    // xmxor -----------------------------------------------------------------

    pub fn xmxor(data: &[u8], key: &[u8]) -> Vec<u8> {
        let n = data.len();
        let mut encoded = vec![0i32; n];
        for i in 0..n {
            let at = (i * 4) & 28;
            let d0 = key[at] as i32;
            let d1 = key[at + 1] as i32;
            let v = data[i] as i32;
            let mut d2 = (((v << 4) | (v >> 4)) & 255) + d0;
            d2 = (!d2) ^ d1;
            d2 = (((d2 & 255) << 3) | ((d2 & 255) >> 5)) & 255;
            d2 = (d2 + d1) & 255;
            d2 = (d2 ^ d0) & 255;
            encoded[n - i - 1] = (!d2) & 255;
        }
        let last = encoded[n - 1] ^ encoded[n - 2];
        let first = encoded[0];
        encoded[0] = ((!last) + first) & 255;
        encoded[1] = ((encoded[0] ^ encoded[n - 1] ^ 254) + encoded[1]) & 255;
        encoded[2] = (encoded[2]
            + ((last - first) ^ (((encoded[1] << 3) | (encoded[1] >> 5)) & 255) ^ 2))
            & 255;
        for i in 0..n - 4 {
            let temp = (((encoded[i + 2] << 3) | (encoded[i + 2] >> 5)) & 255)
                ^ encoded[i + 1]
                ^ ((i + 3) as i32);
            encoded[i + 3] = ((!temp) + encoded[i + 3]) & 255;
        }
        encoded[n - 1] ^= encoded[n - 2];
        let sum: i32 = encoded[1..].iter().sum();
        encoded[0] = ((encoded[0] ^ encoded[1]) + sum) & 255;
        encoded.iter().map(|x| *x as u8).collect()
    }

    // medusa (V3) -----------------------------------------------------------

    pub fn medusa(
        &self,
        url: &str,
        body: Option<&[u8]>,
        ts: i32,
        identity: Option<&DeviceMap>,
    ) -> String {
        if self.mobile_v5 {
            return self.medusa_v5(url, body, ts, identity.unwrap_or(&self.device));
        }
        let who = identity.unwrap_or(&self.device);
        let get = |k: &str| dev_get(who, k).unwrap_or("").to_string();
        let body_md5 = body.map(md5).unwrap_or([0u8; 16]);
        let query = url.split_once('?').map(|x| x.1).unwrap_or(url);
        let query_sm3 = sm3(query.as_bytes());
        let query_body_ts = self.hash_f13(&query_sm3, &body_md5, ts);
        let nested = proto(&[p_s(1, 111), p_s(2, 10), p_s(3, 694367), p_s(5, 586952199)]);
        let message_rand = Self::unsigned(self.rand());
        let env_launch = (self.rand_f64() * 21.0) as i32 + 100;
        let env_pid = (self.rand_f64() * 2000.0) as i32 + 10001;
        let version = get("version_name");
        let env = proto(&[
            p_s(1, env_launch as i64),
            p_s(2, 146331399),
            p_s(3, 146331396),
            p_s(5, 7),
            p_str(6, "v04.06.04.03-bugfix"),
            p_s(7, env_pid as i64),
            p_bytes(12, self.device_proto(Some(who))),
            p_bytes(
                13,
                proto(&[p_s(1, (self.clock)() / 1000), p_s(2, -2), p_s(4, 200)]),
            ),
            p_str(14, &version),
        ]);
        let query_hash = sm3(&[query.as_bytes(), &body_md5, b"none"].concat());
        let message = proto(&[
            p_bytes(1, hex_decode("f7e85ffad7d7dc3bd62ac87057cf6118")),
            p_s(2, 3),
            p_s(3, message_rand),
            p_str(4, "8662"),
            p_str(5, &get("device_id")),
            p_str(6, "1588093228"),
            p_str(7, &version),
            p_str(8, "v04.06.04-ml-android"),
            p_s(9, 67503104),
            p_bytes(10, hex_decode("4001000000000000")),
            p_s(12, ts as i64),
            p_bytes(13, query_body_ts.to_vec()),
            p_bytes(14, query_sm3[..6].to_vec()),
            p_bytes(15, nested),
            p_str(16, &self.process_nonce),
            p_s(17, ts as i64),
            p_bytes(19, query_hash.to_vec()),
            p_str(20, "none"),
            p_s(21, 312),
            p_bytes(23, env),
            p_str(
                24,
                r#"{"cmr":16777216,"cmr2":16777216,"un_h":1879194040,"vpn":0,"kd":0,"fkd":3672518972,"pd":-1872573247,"dyn":"","do":0,"tk":true}"#,
            ),
        ]);
        let r = self.rand();
        let sign_key =
            hex_decode("8ebdfa3806ecc5cee79423e6029ed82540bc2218bb7eaef71cb691f7aa8aa2f5");
        let hash = sm3(&[sign_key.clone(), le32(r).to_vec(), sign_key.clone()].concat());
        let d1 = ((r as u32) >> 16) & 0xff;
        let seed = le32((!(((d1 << 11) | ((r as u32) >> 24)) ^ (d1 >> 5) ^ d1)) as i32);
        let mut transformed =
            [hex_decode("4001000000000000"), Self::xmxor(&message, &hash)].concat();
        transformed.reverse();
        for i in 0..transformed.len() {
            transformed[i] = (transformed[i] as i32 ^ seed[(!i) & 3] as i32) as u8;
        }
        let check = ((query_sm3[0] as i32 & 63) << 14)
            | 0x1800_0001
            | ((query_body_ts[0] as i32 & 63) << 8);
        let mut packed = vec![0x35u8];
        packed.extend_from_slice(&le32(self.rand()));
        packed.extend_from_slice(&le32(check));
        packed.extend_from_slice(&transformed);
        packed.push((r >> 16) as u8);
        packed.push((r >> 24) as u8);
        let encrypted =
            aes_v3::AesV3::new(&hex_decode("f1593376766ea98d34f31b057a9d5be4"), ts, false)
                .encrypt(&packed, &hex_decode("1fe109a4125283f418de9e051a969e12"));
        let version_bytes = hex_decode("03000000f7e85ffad7d7dc3bd62ac87057cf6118");
        let mut prefix = Vec::new();
        let mut i = 0;
        while i < 20 {
            prefix.extend_from_slice(&le32(i32_at(&version_bytes, i, true) ^ ts));
            i += 4;
        }
        let mut out = prefix;
        out.push(r as u8);
        out.push((r >> 8) as u8);
        out.push(0);
        out.push(1);
        out.extend_from_slice(&encrypted);
        b64_encode(&out)
    }

    // medusaV5 --------------------------------------------------------------

    fn medusa_v5(&self, url: &str, body: Option<&[u8]>, ts: i32, who: &DeviceMap) -> String {
        let get = |k: &str| dev_get(who, k).unwrap_or("").to_string();
        let query = sm3(url.split_once('?').map(|x| x.1).unwrap_or(url).as_bytes());
        let body_md5 = body.map(md5).unwrap_or([0u8; 16]);
        let f13 = self.hash_f13(&query, &body_md5, ts);
        // PR #122 raised the outer and message flags from eight zero bytes to
        // 4480000000000000 (recorded in `SIGNING_V5.md`); upstream `0.16.30`
        // signs both envelope shapes with eight zero bytes again, so both
        // former branches collapse to zeros here.
        let flags = [0u8; 8];
        let version = get("version_name");
        let brand = dev_get(who, "device_brand")
            .filter(|s| !s.is_empty())
            .unwrap_or("HONOR")
            .to_string();
        let dtype = get("device_type");
        let counter_block = if self.legacy_envelope {
            proto(&[p_s(1, 1), p_s(2, 1), p_s(3, 1), p_s(5, 1)])
        } else {
            proto(&[p_s(1, 305), p_s(2, 4), p_s(3, 694367), p_s(5, 1621072674)])
        };
        let env = if self.legacy_envelope {
            // Kotlin `Signer.kt` `medusaV5` (commit 101dc55) before PR #122:
            // 14 `env` fields and 14 `env.device` fields, `f5` is the bare
            // process nonce and `f13`/`f16` are absent.
            let device = proto(&[
                p_s(1, 1),
                p_s(2, 2),
                p_str(3, "8662"),
                p_str(4, &get("device_id")),
                p_str(5, &self.process_nonce),
                p_str(6, "!noperm!"),
                p_str(12, "Asia/Shanghai,8"),
                p_str(13, "zh_CN"),
                p_str(22, &get("os_version")),
                p_s(25, self.process_started),
                p_str(30, &dtype),
                p_str(31, &brand),
                p_str(32, &dtype),
                p_str(34, &brand),
            ]);
            proto(&[
                p_str(6, "v04.10.03.04-bugfix"),
                p_str(8, &get("channel")),
                p_bytes(12, device),
                p_str(14, &version),
            ])
        } else {
            let env_launch = (self.rand_f64() * 21.0) as i32 + 100;
            let env_pid = (self.rand_f64() * 2000.0) as i32 + 10001;
            let mobile_fields = vec![
                p_s(1, 1),
                p_s(2, 2),
                p_str(3, "8662"),
                p_str(4, &get("device_id")),
                p_str(5, &self.device_token),
                p_str(6, "!noperm!"),
                p_s(7, -888888),
                p_s(8, -888888),
                p_s(9, 3),
                p_s(10, -888888),
                p_str(11, "!notset!"),
                p_str(12, "Asia/Shanghai,8"),
                p_str(13, "zh_CN"),
                p_s(14, 4),
                PField {
                    tag: 16,
                    value: PVal::Float(0f32),
                },
                PField {
                    tag: 17,
                    value: PVal::Float(0f32),
                },
                PField {
                    tag: 18,
                    value: PVal::Float(0f32),
                },
                PField {
                    tag: 19,
                    value: PVal::Float(0f32),
                },
                PField {
                    tag: 20,
                    value: PVal::Float(0f32),
                },
                PField {
                    tag: 21,
                    value: PVal::Float(0f32),
                },
                p_str(22, &get("os_version")),
                p_s(23, 41),
                p_s(24, 36),
                p_s(25, self.process_started),
                p_s(26, self.process_started),
                p_s(27, self.process_started),
                p_s(28, (self.clock)()),
                p_s(29, -1),
                p_str(30, &dtype),
                p_str(31, &brand),
                p_str(32, &dtype),
                p_str(33, &dtype),
                p_str(34, &brand),
                p_str(35, &brand),
                p_str(36, &brand),
                p_s(38, 31),
            ];
            let device_info = proto(&mobile_fields);
            proto(&[
                p_s(1, env_launch as i64),
                p_s(2, 247235599),
                p_s(3, 247235596),
                p_s(5, 7),
                p_str(6, "v04.10.03.04-bugfix"),
                p_s(7, env_pid as i64),
                p_str(8, &get("channel")),
                p_bytes(12, device_info),
                p_bytes(13, proto(&[p_s(1, ts as i64), p_s(2, -2), p_s(4, 200)])),
                p_str(14, &version),
            ])
        };
        let mut message_fields: Vec<PField> = vec![
            p_bytes(1, hex_decode(V5_MAGIC_HEX)),
            p_s(2, 5),
            p_s(3, Self::unsigned(self.rand())),
            p_str(4, "8662"),
            p_str(5, &get("device_id")),
            p_str(6, V5_LICENSE),
            p_str(7, &version),
            p_str(8, "v04.10.03-ml-android"),
            p_s(9, 0x040a_0300),
            p_bytes(10, flags.to_vec()),
            p_s(12, ts as i64),
            p_bytes(13, f13.to_vec()),
            p_bytes(14, query[..6].to_vec()),
            p_bytes(15, counter_block),
        ];
        if !self.legacy_envelope {
            message_fields.push(p_str(16, &self.device_token));
        }
        message_fields.extend([
            p_s(17, ts as i64),
            p_str(20, "none"),
            p_s(21, self.v5_field21),
            p_bytes(23, env),
            p_str(
                24,
                r#"{"cmr":16777216,"cmr2":16777216,"un_h":11,"vpn":0,"kd":0,"dyn":"","do":1,"tk":true}"#,
            ),
        ]);
        let message = proto(&message_fields);
        let nonce = self.rand();
        let key = hex_decode(V5_SIGNKEY_HEX);
        let hash = sm3(&[key.clone(), le32(nonce).to_vec(), key.clone()].concat());
        let high = ((nonce as u32) >> 16) & 0xff;
        let seed = le32((!(((high << 11) | ((nonce as u32) >> 24)) ^ (high >> 5) ^ high)) as i32);
        let mut transformed = [flags.to_vec(), Self::xmxor(&message, &hash)].concat();
        transformed.reverse();
        for i in 0..transformed.len() {
            transformed[i] = (transformed[i] as i32 ^ seed[(!i) & 3] as i32) as u8;
        }
        let check = 0x1800_0001 | ((query[0] as i32 & 63) << 14) | ((f13[0] as i32 & 63) << 8);
        let mut packed = vec![0xcau8];
        packed.extend_from_slice(&le32(self.rand()));
        packed.extend_from_slice(&le32(check));
        packed.extend_from_slice(&transformed);
        packed.push((nonce >> 16) as u8);
        packed.push((nonce >> 24) as u8);
        let encrypted =
            aes_v3::AesV3::new(&md5(&key[..16]), ts, true).encrypt(&packed, &md5(&key[16..32]));
        let mut prefix = le32(5).to_vec();
        prefix.extend_from_slice(&hex_decode(V5_MAGIC_HEX));
        let tsl = le32(ts);
        for i in 0..prefix.len() {
            prefix[i] = (prefix[i] as i32 ^ tsl[i & 3] as i32) as u8;
        }
        let mut out = prefix;
        out.push(nonce as u8);
        out.push((nonce >> 8) as u8);
        out.push(0);
        out.push(1);
        out.extend_from_slice(&encrypted);
        b64_encode(&out)
    }

    // sign / signPlayback ---------------------------------------------------

    pub fn encode_query(values: &DeviceMap) -> String {
        let mut out = String::with_capacity(query_capacity_hint(values));
        for (i, (key, value)) in values.iter().enumerate() {
            if i > 0 {
                out.push('&');
            }
            encode_pair_into(&mut out, key, value);
        }
        out
    }

    pub fn sign(
        &self,
        base: &str,
        values: &DeviceMap,
        body: Option<&[u8]>,
        identity: Option<&DeviceMap>,
        playback: bool,
    ) -> (String, Vec<(String, String)>, Option<Vec<u8>>) {
        let now = (self.clock)();
        let ts = (now / 1000) as i32;
        let body_md5 = body.map(md5).unwrap_or([0u8; 16]);
        let ticket_query = TicketQuery::new(values, Some(ts));
        let mut query = String::with_capacity(ticket_query.capacity());
        for offset in 0..=127 {
            let ticket = now + offset;
            ticket_query.write_into(&mut query, ticket);
            if self.branch_digest(query.as_bytes(), &body_md5, ts) == 0 {
                let url = format!("{base}?{query}");
                let random = (self.rand_f64() * 65536.0) as i32;
                let mut headers: Vec<(String, String)> = vec![
                    (
                        "User-Agent".to_string(),
                        if playback {
                            PLAYER_UA
                        } else if body.is_some() {
                            VIDEO_UA
                        } else {
                            APP_UA
                        }
                        .to_string(),
                    ),
                    (
                        "Accept".to_string(),
                        "application/json; charset=utf-8,application/x-protobuf".to_string(),
                    ),
                    ("x-ss-req-ticket".to_string(), ticket.to_string()),
                ];
                if !playback {
                    headers.push(("x-tt-request-tag".to_string(), "t=0;n=0".to_string()));
                    headers.push(("passport-sdk-version".to_string(), "50561".to_string()));
                }
                headers.push(("sdk-version".to_string(), "2".to_string()));
                headers.push(("x-xs-from-web".to_string(), "0".to_string()));
                headers.push(("x-khronos".to_string(), ts.to_string()));
                headers.push(("x-ladon".to_string(), b64_encode(&be32(ts))));
                headers.push(("x-argus".to_string(), b64_encode(&le32(ts))));
                headers.push((
                    "x-gorgon".to_string(),
                    self.gorgon(&query, body, ts, random),
                ));
                headers.push(("x-helios".to_string(), self.helios(ts)));
                headers.push((
                    "x-medusa".to_string(),
                    self.medusa(&url, body, ts, identity),
                ));
                headers.push(("x-tt-dt".to_string(), String::new()));
                if playback {
                    headers.push(("x-tt-store-region".to_string(), "cn".to_string()));
                    headers.push(("x-tt-store-region-src".to_string(), "did".to_string()));
                }
                if let Some(b) = body {
                    headers.push((
                        "Content-Type".to_string(),
                        "application/json; charset=UTF-8".to_string(),
                    ));
                    if !playback {
                        headers.push((
                            "x-vc-bdturing-sdk-version".to_string(),
                            "3.7.2.cn".to_string(),
                        ));
                        headers.push(("x-ss-stub".to_string(), hex_encode_upper(&md5(b))));
                    }
                }
                return (url, headers, body.map(|b| b.to_vec()));
            }
        }
        panic!("无法生成请求签名");
    }

    /// V5 `video_tab` GET fallback (Issue #83): signs with empty bytes `Some(&[])`
    /// but emits NO body, NO Content-Type, NO Content-Encoding, NO x-ss-stub.
    pub fn sign_video_tab_get(
        &self,
        base: &str,
        values: &DeviceMap,
        now: i64,
    ) -> (String, Vec<(String, String)>, Option<Vec<u8>>) {
        let ts = (now / 1000) as i32;
        let empty: &[u8] = &[];
        let body_md5 = md5(empty);
        let ticket_query = TicketQuery::new(values, None);
        let mut query = String::with_capacity(ticket_query.capacity());
        for offset in 0..=1023 {
            let ticket = now + offset;
            ticket_query.write_into(&mut query, ticket);
            if self.branch_digest(query.as_bytes(), &body_md5, ts) != 0 {
                continue;
            }
            let url = format!("{base}?{query}");
            let mut headers: Vec<(String, String)> = vec![
                ("User-Agent".to_string(), PLAYER_UA.to_string()),
                (
                    "Accept".to_string(),
                    "application/json; charset=utf-8,application/x-protobuf".to_string(),
                ),
                ("x-ss-req-ticket".to_string(), ticket.to_string()),
                ("sdk-version".to_string(), "2".to_string()),
                ("x-xs-from-web".to_string(), "0".to_string()),
                ("x-khronos".to_string(), ts.to_string()),
                ("x-ladon".to_string(), b64_encode(&be32(ts))),
                ("x-argus".to_string(), b64_encode(&le32(ts))),
                (
                    "x-gorgon".to_string(),
                    self.gorgon(&query, Some(empty), ts, (self.rand_f64() * 65536.0) as i32),
                ),
                ("x-helios".to_string(), self.helios(ts)),
                (
                    "x-medusa".to_string(),
                    self.medusa(
                        &url,
                        Some(empty),
                        ts,
                        if self.mobile_v5 { Some(values) } else { None },
                    ),
                ),
            ];
            if self.mobile_v5 {
                headers.retain(|(k, _)| k == "x-khronos" || k == "x-helios" || k == "x-medusa");
            }
            return (url, headers, None);
        }
        panic!("无法生成 video_tab 签名");
    }

    pub fn sign_playback(
        &self,
        base: &str,
        values: &DeviceMap,
        body: Option<&[u8]>,
        now: i64,
    ) -> (String, Vec<(String, String)>, Option<Vec<u8>>) {
        let ts = (now / 1000) as i32;
        let body_md5 = body.map(md5).unwrap_or([0u8; 16]);
        let ticket_query = TicketQuery::new(values, None);
        let mut query = String::with_capacity(ticket_query.capacity());
        for offset in 0..=1023 {
            let ticket = now + offset;
            ticket_query.write_into(&mut query, ticket);
            if self.branch_digest(query.as_bytes(), &body_md5, ts) != 0 {
                continue;
            }
            let url = format!("{base}?{query}");
            let mut headers: Vec<(String, String)> = vec![
                ("User-Agent".to_string(), PLAYER_UA.to_string()),
                (
                    "Accept".to_string(),
                    "application/json; charset=utf-8,application/x-protobuf".to_string(),
                ),
                ("x-ss-req-ticket".to_string(), ticket.to_string()),
                ("sdk-version".to_string(), "2".to_string()),
                ("x-xs-from-web".to_string(), "0".to_string()),
                ("x-khronos".to_string(), ts.to_string()),
                ("x-ladon".to_string(), b64_encode(&be32(ts))),
                ("x-argus".to_string(), b64_encode(&le32(ts))),
                (
                    "x-gorgon".to_string(),
                    self.gorgon(&query, body, ts, (self.rand_f64() * 65536.0) as i32),
                ),
                ("x-helios".to_string(), self.helios(ts)),
                (
                    "x-medusa".to_string(),
                    self.medusa(
                        &url,
                        body,
                        ts,
                        if self.mobile_v5 { Some(values) } else { None },
                    ),
                ),
            ];
            if self.mobile_v5 {
                headers.retain(|(k, _)| k == "x-khronos" || k == "x-helios" || k == "x-medusa");
            }
            if let Some(b) = body {
                headers.push((
                    "Content-Type".to_string(),
                    "application/json; charset=utf-8".to_string(),
                ));
                headers.push(("x-ss-stub".to_string(), hex_encode_upper(&md5(b))));
            }
            return (url, headers, body.map(|b| b.to_vec()));
        }
        panic!("无法生成播放签名");
    }
}

/// Kotlin `URLEncoder.encode(value,"UTF-8").replace("+","%20").replace("%7E","~")`.
///
/// Java's URLEncoder keeps `[A-Za-z0-9._*-]`, encodes space as `+`, then the
/// Kotlin wrapper rewrites `+`->`%20` and `%7E`->`~`.
pub fn encode_component(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    encode_component_into(&mut out, value);
    out
}

/// Appends the percent-encoded `value` to `out` (see [`encode_component`]).
fn encode_component_into(out: &mut String, value: &str) {
    for b in value.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'.' | b'_' | b'-' | b'*' => {
                out.push(b as char);
            }
            b' ' => out.push_str("%20"),
            b'~' => out.push('~'),
            _ => {
                out.push('%');
                out.push(HEX_UPPER[(b >> 4) as usize] as char);
                out.push(HEX_UPPER[(b & 0x0f) as usize] as char);
            }
        }
    }
}

/// Appends one `key=value` pair, percent-encoded, without a `&` separator.
fn encode_pair_into(out: &mut String, key: &str, value: &str) {
    encode_component_into(out, key);
    out.push('=');
    encode_component_into(out, value);
}

/// Rough encoded size of `values`: percent-encoding costs at most 3× a byte,
/// plus one `=` and one separator per pair.
fn query_capacity_hint(values: &[(String, String)]) -> usize {
    values
        .iter()
        .map(|(key, value)| (key.len() + value.len()) * 3 + 3)
        .sum()
}

/// The ticket-invariant parts of a query on its way to being signed.
///
/// The signer mints the `_rticket` value into the caller's map, and it does so in
/// two ways (`set_ticket` in the Kotlin port): it replaces the value of an
/// existing `_rticket` pair in place — leaving every later pair, plus the `ts`
/// that `sign` appends after `values`, behind the slot — or it pushes a new pair
/// at the very end. Both cases collapse to a constant prefix ending in
/// `_rticket=` and a constant suffix, so each ticket candidate only has to write
/// its own digits instead of re-encoding the whole query.
struct TicketQuery {
    prefix: String,
    suffix: String,
}

impl TicketQuery {
    /// `ts` is `Some` for [`Signer::sign`], which appends `ts=<ts>` after `values`
    /// and before filling the ticket; the playback paths send no `ts`.
    fn new(values: &DeviceMap, ts: Option<i32>) -> Self {
        let slot = values.iter().position(|(key, _)| key == "_rticket");
        let none: &[(String, String)] = &[];
        let (head, tail) = match slot {
            Some(i) => (&values[..i], &values[i + 1..]),
            None => (&values[..], none),
        };

        let mut prefix = String::with_capacity(query_capacity_hint(head) + 24);
        for (key, value) in head {
            encode_pair_into(&mut prefix, key, value);
            prefix.push('&');
        }
        if slot.is_none() {
            if let Some(ts) = ts {
                // `ts` is digits (and possibly `-`), which percent-encoding
                // leaves untouched.
                let _ = write!(prefix, "ts={ts}&");
            }
        }
        prefix.push_str("_rticket=");

        let mut suffix = String::new();
        if slot.is_some() {
            for (key, value) in tail {
                suffix.push('&');
                encode_pair_into(&mut suffix, key, value);
            }
            if let Some(ts) = ts {
                let _ = write!(suffix, "&ts={ts}");
            }
        }

        Self { prefix, suffix }
    }

    /// Writes `prefix + ticket + suffix` into `out`, reusing its allocation.
    fn write_into(&self, out: &mut String, ticket: i64) {
        out.clear();
        out.push_str(&self.prefix);
        let _ = write!(out, "{ticket}");
        out.push_str(&self.suffix);
    }

    fn capacity(&self) -> usize {
        self.prefix.len() + self.suffix.len() + 20
    }
}
