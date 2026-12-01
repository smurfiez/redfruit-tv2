// SPDX-License-Identifier: GPL-3.0-only
// SM3 (GM/T 0004-2012). Ported from hongguoTV commit 101dc55 (Sm3.kt oracle,
// used by Signer.kt). GPL-3.0-only.

const IV: [u32; 8] = [
    0x7380_166f, 0x4914_b2b9, 0x1724_42d7, 0xda8a_0600, 0xa96f_30bc, 0x1631_38aa, 0xe38d_ee4d,
    0xb0fb_0e4e,
];

fn rotl(x: u32, n: u32) -> u32 {
    let k = n & 31;
    if k == 0 {
        x
    } else {
        x.rotate_left(k)
    }
}

fn p0(x: u32) -> u32 {
    x ^ rotl(x, 9) ^ rotl(x, 17)
}

fn p1(x: u32) -> u32 {
    x ^ rotl(x, 15) ^ rotl(x, 23)
}

/// 32-byte SM3 digest of `data`.
pub fn hash(data: &[u8]) -> [u8; 32] {
    let mut v = IV;
    let bit_len = (data.len() as u64) * 8;
    let len = (data.len() + 9).div_ceil(64) * 64;
    let mut msg = vec![0u8; len];
    msg[..data.len()].copy_from_slice(data);
    msg[data.len()] = 0x80;
    for i in (0..8).rev() {
        msg[len - 1 - i] = (bit_len >> (8 * i)) as u8;
    }

    let mut w = [0u32; 68];
    let mut wp = [0u32; 64];
    let mut off = 0usize;
    while off < len {
        for slot in w.iter_mut().take(16) {
            *slot = u32::from_be_bytes([msg[off], msg[off + 1], msg[off + 2], msg[off + 3]]);
            off += 4;
        }
        for j in 16..68 {
            w[j] = p1(w[j - 16] ^ w[j - 9] ^ rotl(w[j - 3], 15)) ^ rotl(w[j - 13], 7) ^ w[j - 6];
        }
        for j in 0..64 {
            wp[j] = w[j] ^ w[j + 4];
        }

        let (mut a, mut b, mut c, mut d) = (v[0], v[1], v[2], v[3]);
        let (mut e, mut f, mut g, mut h) = (v[4], v[5], v[6], v[7]);
        for j in 0..64 {
            let t = if j < 16 { 0x79cc_4519 } else { 0x7a87_9d8a };
            let a12 = rotl(a, 12);
            let ss1 = rotl(a12.wrapping_add(e).wrapping_add(rotl(t, j as u32)), 7);
            let ss2 = ss1 ^ a12;
            let ff = if j < 16 {
                a ^ b ^ c
            } else {
                (a & b) | (a & c) | (b & c)
            };
            let gg = if j < 16 {
                e ^ f ^ g
            } else {
                (e & f) | ((!e) & g)
            };
            let tt1 = ff.wrapping_add(d).wrapping_add(ss2).wrapping_add(wp[j]);
            let tt2 = gg.wrapping_add(h).wrapping_add(ss1).wrapping_add(w[j]);
            d = c;
            c = rotl(b, 9);
            b = a;
            a = tt1;
            h = g;
            g = rotl(f, 19);
            f = e;
            e = p0(tt2);
        }
        v[0] ^= a;
        v[1] ^= b;
        v[2] ^= c;
        v[3] ^= d;
        v[4] ^= e;
        v[5] ^= f;
        v[6] ^= g;
        v[7] ^= h;
    }

    let mut out = [0u8; 32];
    for (i, word) in v.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn known_vectors() {
        assert_eq!(
            hex_encode(&hash(b"")),
            "1ab21d8355cfa17f8e61194831e81a8f22bec8c728fefb747ed035eb5082aa2b"
        );
        assert_eq!(
            hex_encode(&hash(b"abc")),
            "66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0"
        );
    }

    fn hex_encode(b: &[u8]) -> String {
        b.iter().map(|x| format!("{x:02x}")).collect()
    }
}