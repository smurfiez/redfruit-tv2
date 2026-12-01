// SPDX-License-Identifier: GPL-3.0-only
// hashF13 (96-round) — port of Signer.kt `hashF13`/`getIv`/`iv`/`sumMd5`
// (hongguoTV commit 101dc55). Seed 0x9d4a97c2, state selection
// (96,1,3,4,0,6,5,2,0,7,7), final checksum sets bit 5 (mobileV5). GPL-3.0-only.

use super::HASH_TABLE;

/// `getIv` from Signer.kt:82 — 32-bit shifts (not rotations).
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

/// Three chained `getIv` passes over SM3(query), MD5(body), le32(ts).
pub fn iv(query: &[u8], body: &[u8], ts: u32) -> u32 {
    get_iv(get_iv(get_iv(0x2023_0928, query), body), &ts.to_le_bytes())
}

/// `sumMd5` from Signer.kt:97 (12-byte checksum, not a real MD5).
fn sum_md5(data: &[u8]) -> u32 {
    let mut check: u32 = 0x2022_0420;
    for (i, &byte) in data.iter().enumerate().take(12) {
        let temp = (check >> if i & 1 == 0 { 3 } else { 5 }) ^ check;
        check = if i & 1 == 0 {
            (byte as u32) ^ (check << 7)
        } else {
            !((byte as u32) | (check << 11))
        };
        check ^= temp;
    }
    (check | 4) ^ 0x0100_0000
}

const IV_V1: [u32; 6] = [
    0xc4a7_8580, 0xb3c0_fd39, 0xc58c_5686, 0xc9aa_3ba7, 0xf5a7_adf2, 0x963c_2ed1,
];

const INITIAL: [u32; 8] = [
    0x7aba_4fc8, 0x6716_6507, 0x6403_fa00, 0x340f_512f, 984_304_912, 3_005_047_866,
    2_874_125_293, 2_152_413_264,
];

const CHOSEN_MOBILE: [usize; 11] = [96, 1, 3, 4, 0, 6, 5, 2, 0, 7, 7];
const CHOSEN: [[usize; 11]; 6] = [
    [101, 5, 7, 6, 3, 2, 1, 0, 5, 4, 3],
    [96, 0, 6, 7, 5, 3, 2, 1, 5, 4, 4],
    [96, 7, 6, 2, 1, 4, 0, 5, 4, 3, 5],
    [99, 3, 6, 2, 4, 5, 1, 0, 0, 7, 6],
    [96, 0, 5, 6, 7, 3, 1, 2, 5, 4, 4],
    [100, 2, 0, 3, 5, 4, 6, 7, 2, 1, 5],
];

#[derive(Debug)]
pub struct UnsupportedBranch;

/// Port of `Signer.hashF13` (Signer.kt:109-179).
/// `query` is SM3 of the URL query (32 bytes); `body` is MD5 of the raw body (16 bytes).
pub fn hash_f13(query: &[u8], body: &[u8], ts: u32, mobile_v5: bool) -> Result<[u8; 20], UnsupportedBranch> {
    let mut q = [0u8; 32];
    q.copy_from_slice(&query[..32]);
    let mut b = [0u8; 16];
    b.copy_from_slice(&body[..16]);
    let v = iv(&q, &b, ts) & 15;
    let (iv_v1, chosen) = if mobile_v5 {
        if v != 12 {
            return Err(UnsupportedBranch);
        }
        (0x9d4a_97c2u32, CHOSEN_MOBILE)
    } else {
        if !v.is_multiple_of(3) {
            return Err(UnsupportedBranch);
        }
        let index = (v / 3) as usize;
        (IV_V1[index], CHOSEN[index])
    };
    let count = iv_v1.wrapping_add(ts);
    let tt: [u32; 64] = std::array::from_fn(|i| HASH_TABLE[i].rotate_right(count.wrapping_add(1)));
    let shift = count.wrapping_add(2) & 7;
    let mut data = Vec::with_capacity(64);
    data.extend_from_slice(&q);
    data.extend_from_slice(&b);
    data.extend_from_slice(&ts.to_le_bytes());
    for &x in &[0xfa_u32, 0x45, 0x61, 0xd7] {
        data.push(((x | (x << 8)) >> shift) as u8);
    }
    data.extend_from_slice(&[0, 0, 0, 0, 0, 0, 0x01, 0xa0]);
    let mut di: Vec<i32> = data
        .as_chunks::<4>()
        .0
        .iter()
        .map(|c| i32::from_be_bytes(*c))
        .collect();
    for i in 0..112 {
        let x = di[i + 1];
        let y = di[i + 14];
        let n = di[i]
            .wrapping_add(di[i + 9])
            .wrapping_add(x.rotate_left(14) ^ x.rotate_left(25) ^ ((x as u32 >> 3) as i32))
            .wrapping_add(y.rotate_left(13) ^ y.rotate_left(15) ^ ((y as u32 >> 10) as i32));
        di.push(n);
    }
    let initial: [u32; 8] = std::array::from_fn(|i| INITIAL[i].rotate_right(count));
    let mut d = initial;
    for i in 0..chosen[0] {
        let base = iv_v1.wrapping_add(i as u32);
        let n1 = ((d[chosen[3]] ^ d[chosen[4]]) & d[chosen[1]]) ^ d[chosen[3]];
        let n2 = d[chosen[1]].rotate_left(26) ^ d[chosen[1]].rotate_left(21) ^ d[chosen[1]].rotate_left(7);
        let n4 = (di[(base & 127) as usize] as u32)
            .wrapping_add(n1)
            .wrapping_add(n2)
            .wrapping_add(tt[(base & 63) as usize])
            .wrapping_add(d[chosen[5]]);
        let n5 = d[chosen[2]].rotate_left(30) ^ d[chosen[2]].rotate_left(19) ^ d[chosen[2]].rotate_left(10);
        let n6 = (d[chosen[2]] & d[chosen[6]]) | ((d[chosen[2]] | d[chosen[6]]) & d[chosen[7]]);
        let old = d[chosen[9]];
        // Kotlin `d.add(0, d.removeAt(7))`: rotate the 8-word state right once.
        let shifted = d[7];
        for i in (1..8).rev() {
            d[i] = d[i - 1];
        }
        d[0] = shifted;
        d[chosen[10]] = n5.wrapping_add(n6).wrapping_add(n4);
        d[chosen[8]] = old.wrapping_add(n4);
    }
    let mut ret = [0u8; 32];
    for (i, slot) in ret.as_chunks_mut::<4>().0.iter_mut().enumerate() {
        slot.copy_from_slice(&d[i].wrapping_add(initial[i]).to_be_bytes());
    }
    let mut folded = [0u8; 16];
    for i in 0..16 {
        folded[i] = ret[i] ^ ret[i + 16];
    }
    let mut out = [0u8; 20];
    out[..16].copy_from_slice(&folded);
    out[16..].copy_from_slice(&(sum_md5(&folded) | if mobile_v5 { 0x20 } else { 0 }).to_le_bytes());
    Ok(out)
}