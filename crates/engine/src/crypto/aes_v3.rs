// SPDX-License-Identifier: GPL-3.0-only
// AesV3 — protocol-specific AES-shaped carrier cipher.
// Port of AesV3.kt (hongguoTV commit 101dc55). Not standard AES. GPL-3.0-only.

use super::{v5_sbox, vendor_sbox};

pub struct AesV3 {
    keys: Vec<[i32; 4]>,
    box_: Vec<i32>,
    order: [usize; 16],
    con: [usize; 4],
    v5: bool,
}

const CON_V5: [[usize; 4]; 4] = [
    [2, 0, 3, 1],
    [1, 3, 2, 0],
    [3, 2, 1, 0],
    [2, 3, 1, 0],
];
const CON_V3: [[usize; 4]; 4] = [
    [1, 0, 2, 3],
    [2, 0, 3, 1],
    [0, 1, 3, 2],
    [1, 0, 2, 3],
];
const ORDER_V5: [[usize; 16]; 4] = [
    [0, 9, 14, 15, 4, 13, 2, 7, 8, 1, 6, 3, 12, 5, 10, 11],
    [0, 9, 14, 11, 4, 13, 2, 3, 8, 1, 6, 15, 12, 5, 10, 7],
    [0, 9, 14, 3, 4, 13, 2, 15, 8, 1, 6, 11, 12, 5, 10, 7],
    [0, 9, 14, 15, 4, 13, 2, 3, 8, 1, 6, 11, 12, 5, 10, 7],
];
const ORDER_V3: [[usize; 16]; 4] = [
    [0, 9, 14, 11, 4, 13, 2, 7, 8, 1, 6, 15, 12, 5, 10, 3],
    [0, 9, 14, 15, 4, 13, 2, 7, 8, 1, 6, 3, 12, 5, 10, 11],
    [0, 9, 14, 7, 4, 13, 2, 11, 8, 1, 6, 3, 12, 5, 10, 15],
    [0, 9, 14, 11, 4, 13, 2, 7, 8, 1, 6, 15, 12, 5, 10, 3],
];
const INITIAL_V5: [i32; 4] = [0xbbb5_de72u32 as i32, 0xd463_8d5bu32 as i32, 0x92a5_f73bu32 as i32, 0x89f8_a1c9u32 as i32];
const INITIAL_V3: [i32; 4] = [0xca02_5ddcu32 as i32, 0x823d_c546u32 as i32, 0xc942_0583u32 as i32, 0xc298_225fu32 as i32];

impl AesV3 {
    pub fn new(key: &[u8], timestamp: i32, v5: bool) -> Self {
        let word = (timestamp & 3) as usize;
        let sbox = if v5 { v5_sbox() } else { vendor_sbox() };
        let box_: Vec<i32> = sbox[word * 256..(word + 1) * 256]
            .iter()
            .map(|b| *b as i32)
            .collect();
        let con: [usize; 4] = (if v5 { CON_V5 } else { CON_V3 })[word];
        let order: [usize; 16] = (if v5 { ORDER_V5 } else { ORDER_V3 })[word];
        let initial = (if v5 { INITIAL_V5 } else { INITIAL_V3 })[word];

        let le = initial.to_le_bytes();
        let mut seed16 = Vec::with_capacity(16);
        for _ in 0..4 {
            seed16.extend_from_slice(&le);
        }
        let mut expanded: Vec<i32> = seed16
            .iter()
            .enumerate()
            .map(|(i, b)| (*b as i32) ^ (key[i] as i32))
            .collect();
        expanded.extend(std::iter::repeat_n(0, 32));
        let mut rounds = 8i32;
        for i in 4..12usize {
            let at = 4 * (i - 1);
            let mut a = expanded[at];
            let mut b = expanded[at + 1];
            let mut c = expanded[at + 2];
            let mut d = expanded[at + 3];
            if i & 3 == 0 {
                let t = ((initial >> (rounds & 24)) ^ box_[b as usize]) & 255;
                b = box_[c as usize];
                c = box_[d as usize];
                d = box_[a as usize];
                a = t;
            }
            rounds += 2;
            expanded[at + 4] = a ^ expanded[at - 12];
            expanded[at + 5] = b ^ expanded[at - 11];
            expanded[at + 6] = c ^ expanded[at - 10];
            expanded[at + 7] = d ^ expanded[at - 9];
        }
        let keys: Vec<[i32; 4]> = (0..12)
            .map(|k| {
                [
                    expanded[k * 4],
                    expanded[k * 4 + 1],
                    expanded[k * 4 + 2],
                    expanded[k * 4 + 3],
                ]
            })
            .collect();
        Self { keys, box_, order, con, v5 }
    }

    fn block(&self, value: &[u8]) -> [u8; 16] {
        let mut rows: [[i32; 4]; 4] = std::array::from_fn(|i| {
            std::array::from_fn(|j| value[i * 4 + j] as i32)
        });
        let add_con = |rows: &mut [[i32; 4]; 4], offset: usize| {
            for (i, row) in rows.iter_mut().enumerate() {
                for (j, cell) in row.iter_mut().enumerate() {
                    *cell ^= self.keys[offset + i][self.con[j]];
                }
            }
        };
        add_con(&mut rows, 0);
        for round in 1..=2usize {
            for row in rows.iter_mut() {
                for cell in row.iter_mut() {
                    *cell = self.box_[*cell as usize];
                }
            }
            let before = rows;
            for i in 0..4 {
                rows[i] = before[self.con[i]];
            }
            let flat: [i32; 16] = std::array::from_fn(|i| rows[i / 4][i % 4]);
            for i in 0..16 {
                rows[i / 4][i % 4] = flat[self.order[i]];
            }
            if round == 1 {
                for row in rows.iter_mut() {
                    let old = *row;
                    *row = std::array::from_fn(|it| old[self.con[it]]);
                }
                let xt = |x: i32| ((x << 1) ^ if x & 128 != 0 { 0x1b } else { 0 }) & 255;
                // Column-wise MixColumns step: one index spans all four rows.
                #[allow(clippy::needless_range_loop)]
                for i in 0..4 {
                    let t = rows[0][i] ^ rows[1][i] ^ rows[2][i] ^ rows[3][i];
                    let u = rows[0][i];
                    rows[0][i] ^= t ^ xt(rows[0][i] ^ rows[1][i]);
                    rows[1][i] ^= t ^ xt(rows[1][i] ^ rows[2][i]);
                    rows[2][i] ^= t ^ xt(rows[2][i] ^ rows[3][i]);
                    rows[3][i] ^= t ^ xt(rows[3][i] ^ u);
                }
            }
            add_con(&mut rows, round * 4);
        }
        for (i, row) in rows.iter_mut().enumerate() {
            for (j, cell) in row.iter_mut().enumerate() {
                *cell ^= self.keys[4 + i][j];
            }
        }
        let mut out = [0u8; 16];
        for i in 0..4 {
            for j in 0..4 {
                out[i * 4 + j] = rows[i][j] as u8;
            }
        }
        out
    }

    pub fn encrypt(&self, source: &[u8], iv: &[u8]) -> Vec<u8> {
        assert!(source.len() >= 248, "AesV3.encrypt requires source.size >= 248");
        let (wire, compact): ([usize; 8], [usize; 8]) = if self.v5 {
            ([6, 5, 3, 4, 2, 7, 1, 0], [1, 7, 3, 6, 2, 0, 4, 5])
        } else {
            ([5, 6, 2, 4, 3, 1, 0, 7], [1, 6, 0, 7, 2, 4, 5, 3])
        };
        let mut plaintext = [0u8; 32];
        for i in 0..31 {
            for j in 0..8 {
                plaintext[i] |= ((source[i * 8 + j] >> wire[j]) & 1) << compact[j];
            }
        }
        plaintext[31] = 1;
        let mut p0 = [0u8; 16];
        p0.copy_from_slice(&plaintext[..16]);
        let first = self.block(&super::xor_bytes(&p0, iv));
        let mut p1 = [0u8; 16];
        p1.copy_from_slice(&plaintext[16..32]);
        let second = self.block(&super::xor_bytes(&p1, &first));
        let mut key = first.to_vec();
        key.extend_from_slice(&second);
        let mut out = source.to_vec();
        for (i, k) in key.iter().enumerate().take(31) {
            for j in 0..8 {
                let at = i * 8 + j;
                out[at] = ((out[at] as i32 & !(1 << wire[j])) | (((*k as i32 >> compact[j]) & 1) << wire[j])) as u8;
            }
        }
        let mut result = vec![key[key.len() - 1]];
        result.extend_from_slice(&out);
        result
    }
}
