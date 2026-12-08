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

/// Compress one 64-byte block into the chaining state `v`.
fn compress(v: &mut [u32; 8], block: &[u8], w: &mut [u32; 68], wp: &mut [u32; 64]) {
    for (slot, word) in w.iter_mut().take(16).zip(block.as_chunks::<4>().0) {
        *slot = u32::from_be_bytes(*word);
    }
    for j in 16..68 {
        w[j] = p1(w[j - 16] ^ w[j - 9] ^ rotl(w[j - 3], 15)) ^ rotl(w[j - 13], 7) ^ w[j - 6];
    }
    for (j, slot) in wp.iter_mut().enumerate() {
        *slot = w[j] ^ w[j + 4];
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

/// 32-byte SM3 digest of `data`.
///
/// Streams the input through one 64-byte stack block instead of materialising
/// the padded message, so a hash costs no allocation at any call site.
pub fn hash(data: &[u8]) -> [u8; 32] {
    const BLOCK: usize = 64;

    let mut v = IV;
    let mut w = [0u32; 68];
    let mut wp = [0u32; 64];
    let mut block = [0u8; BLOCK];

    let chunks = data.as_chunks::<BLOCK>();
    for full in chunks.0 {
        compress(&mut v, full, &mut w, &mut wp);
    }

    // Padding: the remainder, then 0x80, zeros up to byte 56, then the 64-bit
    // big-endian bit length. The 0x80 itself needs room before byte 56, so a
    // remainder of 56..=63 bytes spills into one extra block.
    let rest = chunks.1;
    block[..rest.len()].copy_from_slice(rest);
    block[rest.len()] = 0x80;
    if rest.len() >= BLOCK - 8 {
        compress(&mut v, &block, &mut w, &mut wp);
        block = [0u8; BLOCK];
    }
    block[BLOCK - 8..].copy_from_slice(&((data.len() as u64) * 8).to_be_bytes());
    compress(&mut v, &block, &mut w, &mut wp);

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
        // Lengths 55/56/63/64 pin the padding spill branch: 56..=63 bytes
        // cannot fit their length suffix in the current block and must spill
        // into one extra block (openssl `dgst -sm3` digests).
        for (len, digest) in [
            (
                55,
                "288337eef51eec62e7544d7270424c8dbe656254c99852870a73b2453a6a7fb1",
            ),
            (
                56,
                "ba00ebedaab54065a5fd4f9f56326016203166bcee3eed44ea868d59d67aa3c8",
            ),
            (
                63,
                "587308543551881ebd70d27ad358ff5dcdf24ac54822e2f7b7c3edce0985d21b",
            ),
            (
                64,
                "616ec433c359e7c2b19f360e2b8f2a1b6e9ed76b8dc1a7d207b31a5341c611e9",
            ),
        ] {
            assert_eq!(
                hex_encode(&hash(&vec![b'a'; len])),
                digest,
                "sm3 spill vector at {len} bytes"
            );
        }
    }

    fn hex_encode(b: &[u8]) -> String {
        b.iter().map(|x| format!("{x:02x}")).collect()
    }
}