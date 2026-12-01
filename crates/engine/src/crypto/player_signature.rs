// SPDX-License-Identifier: GPL-3.0-only
// PlayerSignature — 7.3.5.32 Gorgon/Argus/Ladon single-video signer.
// Port of PlayerSignature.kt (hongguoTV commit 101dc55; Argus/Simon structure
// adapted from tr4cex/TikTok-Encryption MIT). GPL-3.0-only.

use super::{b64_encode, hex_decode, hex_encode, i64_at, le64, md5, sm3};
use aes::cipher::block_padding::Pkcs7;
use aes::cipher::{BlockEncryptMut, KeyIvInit};

type Enc = cbc::Encryptor<aes::Aes128>;

#[derive(Clone, Debug)]
enum PVal {
    Num(i64),
    Bytes(Vec<u8>),
    Str(String),
}

/// PlayerSignature proto: plain (non-zigzag) varint; empty byte arrays ARE emitted.
fn proto(fields: &[(i32, PVal)]) -> Vec<u8> {
    let mut out = Vec::new();
    for (tag, value) in fields {
        match value {
            PVal::Num(n) => {
                varint((*tag << 3) as u64, &mut out);
                varint(*n as u64, &mut out);
            }
            PVal::Bytes(b) => {
                varint((((*tag) << 3) | 2) as u64, &mut out);
                varint(b.len() as u64, &mut out);
                out.extend_from_slice(b);
            }
            PVal::Str(s) => {
                let b = s.as_bytes();
                varint((((*tag) << 3) | 2) as u64, &mut out);
                varint(b.len() as u64, &mut out);
                out.extend_from_slice(b);
            }
        }
    }
    out
}

fn varint(mut n: u64, out: &mut Vec<u8>) {
    while n >> 7 != 0 {
        out.push((n as u8 & 127) | 128);
        n >>= 7;
    }
    out.push(n as u8);
}

fn word(b: &[u8], at: usize) -> i64 {
    i64_at(b, at, true)
}

fn pad(b: &[u8]) -> Vec<u8> {
    let p = 16 - b.len() % 16;
    let mut v = b.to_vec();
    for _ in 0..p {
        v.push(p as u8);
    }
    v
}

pub struct PlayerSignature;

impl PlayerSignature {
    pub fn headers(
        &self,
        query: &str,
        body: Option<&[u8]>,
        device_id: &str,
        now: i64,
        nonce: &[u8; 11],
    ) -> Vec<(String, String)> {
        let ts = now / 1000;
        let mut input = md5(query.as_bytes())[..4].to_vec();
        match body {
            Some(b) => input.extend_from_slice(&md5(b)[..4]),
            None => input.extend_from_slice(&[0u8; 4]),
        }
        input.extend_from_slice(&[0u8; 4]);
        input.extend_from_slice(&hex_decode("00060b1c"));
        input.extend_from_slice(&((ts as i32).to_be_bytes()));
        let key = hex_decode("44b9b9d9a4aef9fca493aa757ca3c2c4a496938f");
        for i in 0..input.len() {
            input[i] ^= key[i];
        }
        for i in 0..input.len() {
            let v = input[i] as i32 & 255;
            let swapped = ((v << 4) | (v >> 4)) & 255;
            let next = input[(i + 1) % input.len()] as i32 & 255;
            let rev = bit_reverse8(((swapped ^ next) & 255) as u8) as i32;
            input[i] = (rev ^ 0xeb) as u8;
        }
        let mut headers: Vec<(String, String)> = vec![
            (
                "X-Gorgon".to_string(),
                hex_encode(&[hex_decode("8404401c0000"), input].concat()),
            ),
            ("X-Khronos".to_string(), ts.to_string()),
            ("X-SS-Req-Ticket".to_string(), now.to_string()),
            ("X-Argus".to_string(), self.argus(query, body, device_id, ts, nonce)),
            ("X-Ladon".to_string(), self.ladon(ts, &nonce[2..6])),
        ];
        if let Some(b) = body {
            headers.push(("X-SS-STUB".to_string(), hex_encode(&md5(b)).to_uppercase()));
        }
        headers
    }

    fn ladon(&self, ts: i64, salt: &[u8]) -> String {
        let mut ascii_in = salt.to_vec();
        ascii_in.extend_from_slice(b"8662");
        let ascii = hex_encode(&md5(&ascii_in));
        let ab = ascii.as_bytes();
        let mut queue: std::collections::VecDeque<i64> = std::collections::VecDeque::new();
        queue.push_back(word(ab, 16));
        queue.push_back(word(ab, 24));
        let mut left = word(ab, 0);
        let mut right = word(ab, 8);
        let mut keys = [0i64; 34];
        for (i, slot) in keys.iter_mut().enumerate() {
            *slot = left;
            let next = (right.rotate_right(8).wrapping_add(left)) ^ (i as i64);
            queue.push_back(next);
            left = next ^ left.rotate_left(3);
            right = queue.pop_front().unwrap();
        }
        let data = pad(format!("{ts}-1611921764-8662").as_bytes());
        let mut result = salt.to_vec();
        let mut at = 0;
        while at < data.len() {
            let mut a = word(&data, at);
            let mut b = word(&data, at + 8);
            for k in keys {
                b = k ^ a.wrapping_add(b.rotate_right(8));
                a = b ^ a.rotate_left(3);
            }
            result.extend_from_slice(&le64(a));
            result.extend_from_slice(&le64(b));
            at += 16;
        }
        b64_encode(&result)
    }

    fn argus(&self, query: &str, body: Option<&[u8]>, device_id: &str, ts: i64, nonce: &[u8; 11]) -> String {
        let random = (i32::from_le_bytes([nonce[6], nonce[7], nonce[8], nonce[9]]) as i64) & 0x7fff_ffff;
        let nested = proto(&[
            (1, PVal::Num(1)),
            (2, PVal::Num(1)),
            (3, PVal::Num(1)),
            (7, PVal::Num(3348294860i64)),
        ]);
        let environment = proto(&[
            (1, PVal::Str("25053RT47C".to_string())),
            (2, PVal::Str("16".to_string())),
            (3, PVal::Str("update_64".to_string())),
            (4, PVal::Num(2147483648i64)),
        ]);
        let body_md5 = body.map(md5).unwrap_or([0u8; 16]);
        let message = proto(&[
            (1, PVal::Num(0x40401252)),
            (2, PVal::Num(2)),
            (3, PVal::Num(random)),
            (4, PVal::Str("8662".to_string())),
            (5, PVal::Str(device_id.to_string())),
            (6, PVal::Str("1611921764".to_string())),
            (7, PVal::Str("7.3.5.32".to_string())),
            (8, PVal::Str("v04.07.01-ml-android".to_string())),
            (9, PVal::Num(135135744)),
            (10, PVal::Bytes(vec![0u8; 8])),
            (11, PVal::Num(0)),
            (12, PVal::Num(ts * 2)),
            (13, PVal::Bytes(sm3(&body_md5)[..6].to_vec())),
            (14, PVal::Bytes(sm3(query.as_bytes())[..6].to_vec())),
            (15, PVal::Bytes(nested)),
            (16, PVal::Bytes(Vec::new())),
            (20, PVal::Str("none".to_string())),
            (21, PVal::Num(738)),
            (23, PVal::Bytes(environment)),
            (25, PVal::Num(2)),
        ]);
        let secret = hex_decode("ac1adaae95a7af94a5114ab3b3a97dd80050aa0a39314c40528caec95256c28c");
        let derived = sm3(&[secret.clone(), hex_decode("3ccc567b"), secret.clone()].concat());
        let mut keys = [0i64; 72];
        for (i, slot) in keys.iter_mut().enumerate().take(4) {
            *slot = word(&derived, i * 8);
        }
        for i in 4..72 {
            let x = keys[i - 1].rotate_right(3) ^ keys[i - 3];
            keys[i] = !keys[i - 4]
                ^ x
                ^ x.rotate_right(1)
                ^ (((0x3dc94c3a046d678b_u64 >> ((i - 4) % 62)) & 1) as i64)
                ^ 3;
        }
        let blocks = pad(&message);
        let mut encrypted = Vec::new();
        let mut at = 0;
        while at < blocks.len() {
            let mut a = word(&blocks, at);
            let mut b = word(&blocks, at + 8);
            for k in keys {
                let next = a
                    ^ (b.rotate_left(1) & b.rotate_left(8))
                    ^ b.rotate_left(2)
                    ^ k;
                a = b;
                b = next;
            }
            encrypted.extend_from_slice(&le64(a));
            encrypted.extend_from_slice(&le64(b));
            at += 16;
        }
        let mask = hex_decode("d04ffdffd04ffdff");
        let scrambled: Vec<u8> = encrypted
            .iter()
            .enumerate()
            .map(|(i, b)| b ^ mask[i % 8])
            .collect();
        let mut inner = mask.clone();
        inner.extend_from_slice(&scrambled);
        inner.reverse();
        let mut container = hex_decode("a6e783ee7001100918");
        container.extend_from_slice(&inner);
        container.extend_from_slice(&hex_decode("567b"));
        let key = md5(&secret[..16]);
        let iv = md5(&secret[16..32]);
        let mut buf = container.clone();
        buf.resize(container.len() + 16, 0);
        let ct = Enc::new((&key).into(), (&iv).into())
            .encrypt_padded_mut::<Pkcs7>(&mut buf, container.len())
            .unwrap()
            .to_vec();
        let mut out = hex_decode("3ccc");
        out.extend_from_slice(&ct);
        b64_encode(&out)
    }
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