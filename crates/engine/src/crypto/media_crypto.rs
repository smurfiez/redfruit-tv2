// SPDX-License-Identifier: GPL-3.0-only
// MediaCrypto — Spade URL crypto + MP4 CENC AES-CTR sample decryption.
// Port of MediaCrypto.kt (hongguoTV commit 101dc55; Kotlin adaptation of
// drpys 22261ad). GPL-3.0-only.

use crate::crypto::{b64_decode, hex_decode};
use aes::cipher::block_padding::NoPadding;
use aes::cipher::{BlockDecrypt, BlockEncrypt, BlockEncryptMut, KeyInit, KeyIvInit};
use sha2::{Digest, Sha512};

type CbcEnc = cbc::Encryptor<aes::Aes128>;

#[derive(Clone, Debug)]
pub struct Sample {
    pub start: i64,
    pub end: i64,
    pub iv: [u8; 16],
    pub encrypted_offset: i64,
}

#[derive(Clone, Debug)]
pub struct Prepared {
    pub header: Vec<u8>,
    pub samples: Vec<Sample>,
}

fn u32_at(d: &[u8], at: usize) -> u32 {
    ((d[at] as u32) << 24) | ((d[at + 1] as u32) << 16) | ((d[at + 2] as u32) << 8) | d[at + 3] as u32
}
fn i32_at(d: &[u8], at: usize) -> i32 {
    u32_at(d, at) as i32
}
fn i64_at(d: &[u8], at: usize) -> i64 {
    ((u32_at(d, at) as i64) << 32) | u32_at(d, at + 4) as i64
}

/// Port of `MediaCrypto.deriveKey`.
pub fn derive_key(value: &str) -> Result<[u8; 16], crate::error::EngineError> {
    let raw = b64_decode(value);
    if raw.len() < 3 {
        return Err(crate::error::EngineError::Crypto("内容密钥格式异常".into()));
    }
    let x = raw[0] ^ raw[1] ^ raw[2];
    let length = (raw.len() as i64 - x as i64 + 47).min(raw.len() as i64 - 1);
    if length < 33 {
        return Err(crate::error::EngineError::Crypto("内容密钥格式异常".into()));
    }
    let mut work = raw[1..1 + length as usize].to_vec();
    let mut a: i64 = 85;
    let mut b: i64 = 246;
    for (i, slot) in work.iter_mut().enumerate() {
        let old = *slot as i64;
        let previous = if i & 1 != 0 { a } else { b };
        if i & 1 != 0 {
            a = old;
        } else {
            b = old;
        }
        *slot = (-21 - (i as i64).count_ones() as i64 + (previous ^ old)) as u8;
    }
    let ascii = &work[1..33];
    let hexstr: String = ascii.iter().map(|b| *b as char).collect();
    let key = hex_decode(&hexstr);
    if key.len() != 16 {
        return Err(crate::error::EngineError::Crypto("内容密钥格式异常".into()));
    }
    let mut out = [0u8; 16];
    out.copy_from_slice(&key);
    Ok(out)
}

fn sha512(d: &[u8]) -> [u8; 64] {
    let mut h = Sha512::new();
    h.update(d);
    h.finalize().into()
}

/// Port of `MediaCrypto.decryptUrl`.
pub fn decrypt_url(value: &str, seed: &[u8]) -> Result<String, crate::error::EngineError> {
    let raw = b64_decode(value);
    if raw.len() < 20 || raw[0] != 0xa8 || raw[2] != 1 || raw[3] != 0 {
        return Err(crate::error::EngineError::Crypto("无效的播放地址".into()));
    }
    let constants = hex_decode(
        "4dd4c2e6b83162090e52b3c7a6733ba41cb2462b829ab58a196b39db57177524f49baf7f08e8d68d26a72e37c1a95a2f1f05a51892aef2949732b62a38aadd58",
    );
    let h = sha512(&[sha512(seed).to_vec(), constants].concat());
    let n = (raw.len() - 4) / 16 * 16;
    let ct = &raw[4..4 + n];
    let buf = ct.to_vec();
    let aes = aes::Aes128::new((&h[..16]).into());
    let mut prev: [u8; 16] = h[16..32].try_into().unwrap();
    let mut dec = vec![0u8; buf.len()];
    for (bi, chunk) in buf.chunks(16).enumerate() {
        let mut block: [u8; 16] = chunk.try_into().unwrap();
        aes.decrypt_block((&mut block).into());
        for i in 0..16 {
            dec[bi * 16 + i] = block[i] ^ prev[i];
        }
        prev.copy_from_slice(chunk);
    }
    let dec = dec;
    let mut end = dec.len();
    let padding = dec[dec.len() - 1] as usize;
    if (1..=16).contains(&padding) && padding <= end {
        end -= padding;
    }
    while end > 0 && dec[end - 1] == 0 {
        end -= 1;
    }
    Ok(String::from_utf8_lossy(&dec[..end]).into_owned())
}

// --- MP4 box parsing -------------------------------------------------------

struct Mp4Box {
    start: usize,
    end: usize,
    body: usize,
    type_: [u8; 4],
}

fn read_box(data: &[u8], at: usize, limit: usize) -> Option<Mp4Box> {
    if at + 8 > limit {
        return None;
    }
    let mut size = u32_at(data, at) as i64;
    let mut header = 8usize;
    if size == 1 {
        if at + 16 > limit {
            return None;
        }
        size = i64_at(data, at + 8);
        header = 16;
    }
    if size == 0 {
        size = (limit - at) as i64;
    }
    if size < header as i64 || size > (limit - at) as i64 {
        return None;
    }
    let mut t = [0u8; 4];
    t.copy_from_slice(&data[at + 4..at + 8]);
    Some(Mp4Box { start: at, end: at + size as usize, body: at + header, type_: t })
}

fn box_type(b: &Mp4Box) -> String {
    String::from_utf8_lossy(&b.type_).into_owned()
}

fn find_box(data: &[u8], name: &str, start: usize, limit: usize) -> Option<Mp4Box> {
    let target = name.as_bytes()[0];
    let mut at = start;
    while at + 8 <= limit {
        if data[at + 4] == target {
            if let Some(b) = read_box(data, at, limit) {
                if box_type(&b) == name {
                    return Some(b);
                }
            }
        }
        at += 1;
    }
    None
}

/// Port of `MediaCrypto.headerEnd`.
pub fn header_end(first: &[u8], total: i64) -> Result<usize, crate::error::EngineError> {
    if first.len() < 16 || &first[4..8] != b"ftyp" {
        return Err(crate::error::EngineError::InvalidModel("不支持的视频容器".into()));
    }
    let ftyp = u32_at(first, 0) as usize;
    if ftyp < 8 || ftyp + 8 > first.len() || &first[ftyp + 4..ftyp + 8] != b"moov" {
        return Err(crate::error::EngineError::InvalidModel("视频索引不在文件开头".into()));
    }
    let size = u32_at(first, ftyp) as usize;
    let end = ftyp + size;
    if size < 8 || end as i64 > total || end > 8 * 1024 * 1024 {
        return Err(crate::error::EngineError::InvalidModel("视频索引大小异常".into()));
    }
    Ok(end)
}

fn count_at(data: &[u8], at: usize, limit: usize) -> Result<usize, crate::error::EngineError> {
    if at + 4 > limit {
        return Err(crate::error::EngineError::InvalidModel("索引越界".into()));
    }
    let v = u32_at(data, at);
    if v > 200000 {
        return Err(crate::error::EngineError::InvalidModel("索引数量过大".into()));
    }
    Ok(v as usize)
}

/// Upper bound on the `moov` index size. `prepare` rejects a larger index from
/// the 8-byte box header alone, before the header buffer is copied or any
/// per-track tables are built (`MAX_MOOV_BYTES`, Phase 1 Task 3).
pub const MAX_MOOV_BYTES: usize = 16 * 1024 * 1024;

fn invalid(msg: &str) -> crate::error::EngineError {
    crate::error::EngineError::InvalidModel(msg.into())
}

/// Bounds check for a box body: `n` bytes must be readable from `at` within
/// `limit`. Truncated auxiliary tables must fail closed, never panic.
fn need(at: usize, n: usize, limit: usize) -> Result<(), crate::error::EngineError> {
    if at > limit || n > limit - at {
        return Err(invalid("索引越界"));
    }
    Ok(())
}

/// Port of `MediaCrypto.prepare`.
pub fn prepare(data: &[u8], key: Option<&[u8; 16]>) -> Result<Prepared, crate::error::EngineError> {
    if key.is_none() {
        return Ok(Prepared { header: data.to_vec(), samples: Vec::new() });
    }
    if data.len() < 16 {
        return Err(invalid("视频索引不完整"));
    }
    // Reject an oversized `moov` from its declared size before allocating the
    // patched header copy.
    let at = u32_at(data, 0) as usize;
    if at < 8 || at > data.len() - 8 {
        return Err(invalid("视频索引不完整"));
    }
    let declared = match u32_at(data, at) as usize {
        0 => data.len() - at,
        1 => {
            if at + 16 > data.len() {
                return Err(invalid("视频索引不完整"));
            }
            let size = i64_at(data, at + 8);
            if size < 16 {
                return Err(invalid("视频索引不完整"));
            }
            size as usize
        }
        size => size,
    };
    if declared > MAX_MOOV_BYTES {
        return Err(invalid("视频索引过大"));
    }
    if declared > data.len() - at {
        return Err(invalid("视频索引不完整"));
    }
    let moov = read_box(data, at, data.len())
        .ok_or_else(|| crate::error::EngineError::InvalidModel("视频索引不完整".into()))?;
    if box_type(&moov) != "moov" {
        return Err(crate::error::EngineError::InvalidModel("视频索引不完整".into()));
    }
    let mut samples: Vec<Sample> = Vec::new();
    // The range probe can extend into encrypted mdat bytes. Only ftyp + moov
    // are a clear header; media samples must always pass through decrypt().
    let mut header = data[..moov.end].to_vec();
    let mut cursor = moov.body;
    while cursor < moov.end {
        let track = read_box(data, cursor, moov.end)
            .ok_or_else(|| crate::error::EngineError::InvalidModel("视频轨道格式异常".into()))?;
        cursor = track.end;
        if box_type(&track) != "trak" {
            continue;
        }
        let stbl = match find_box(data, "stbl", track.body, track.end) {
            Some(b) => b,
            None => continue,
        };
        let saiz = match find_box(data, "saiz", stbl.body, stbl.end) {
            Some(b) => b,
            None => continue,
        };
        let saio = find_box(data, "saio", stbl.body, stbl.end)
            .ok_or_else(|| crate::error::EngineError::InvalidModel("视频加密索引缺失".into()))?;
        let stsz = find_box(data, "stsz", stbl.body, stbl.end)
            .ok_or_else(|| crate::error::EngineError::InvalidModel("样本索引缺失".into()))?;
        let stsc = find_box(data, "stsc", stbl.body, stbl.end)
            .ok_or_else(|| crate::error::EngineError::InvalidModel("块索引缺失".into()))?;
        let chunks = find_box(data, "stco", stbl.body, stbl.end)
            .or_else(|| find_box(data, "co64", stbl.body, stbl.end))
            .ok_or_else(|| crate::error::EngineError::InvalidModel("块偏移缺失".into()))?;

        need(stsz.body, 8, stsz.end)?;
        let default_size = u32_at(data, stsz.body + 4);
        let n = count_at(data, stsz.body + 8, stsz.end)?;
        if default_size == 0 && stsz.body + 12 + n * 4 > stsz.end {
            return Err(crate::error::EngineError::InvalidModel("样本索引截断".into()));
        }
        let sizes: Vec<i64> = (0..n)
            .map(|i| if default_size > 0 { default_size as i64 } else { u32_at(data, stsz.body + 12 + i * 4) as i64 })
            .collect();
        let chunk_count = count_at(data, chunks.body + 4, chunks.end)?;
        let width = if box_type(&chunks) == "co64" { 8 } else { 4 };
        if chunks.body + 8 + chunk_count * width > chunks.end {
            return Err(crate::error::EngineError::InvalidModel("块偏移截断".into()));
        }
        let offsets: Vec<i64> = (0..chunk_count)
            .map(|i| {
                let at = chunks.body + 8 + i * width;
                if width == 8 { i64_at(data, at) } else { u32_at(data, at) as i64 }
            })
            .collect();
        let entry_count = count_at(data, stsc.body + 4, stsc.end)?;
        if stsc.body + 8 + entry_count * 12 > stsc.end || entry_count == 0 {
            return Err(crate::error::EngineError::InvalidModel("块索引截断".into()));
        }
        let entries: Vec<(usize, usize)> = (0..entry_count)
            .map(|i| (u32_at(data, stsc.body + 8 + i * 12) as usize, u32_at(data, stsc.body + 12 + i * 12) as usize))
            .collect();

        need(saiz.body, 4, saiz.end)?;
        let size_base = saiz.body + 4 + if i32_at(data, saiz.body) & 1 != 0 { 8 } else { 0 };
        if size_base + 5 > saiz.end {
            return Err(crate::error::EngineError::InvalidModel("辅助索引截断".into()));
        }
        let aux_default = data[size_base] as usize;
        let aux_count = count_at(data, size_base + 1, saiz.end)?;
        if aux_count != n || (aux_default == 0 && size_base + 5 + n > saiz.end) {
            return Err(crate::error::EngineError::InvalidModel("辅助索引数量不一致".into()));
        }
        let aux_sizes: Vec<usize> = (0..n)
            .map(|i| if aux_default > 0 { aux_default } else { data[size_base + 5 + i] as usize })
            .collect();
        need(saio.body, 8, saio.end)?;
        let offset_base = saio.body + 4 + if i32_at(data, saio.body) & 1 != 0 { 8 } else { 0 };
        let offset_width = if data[saio.body] as usize == 1 { 8 } else { 4 };
        if count_at(data, offset_base, saio.end)? != 1 || offset_base + 4 + offset_width > saio.end {
            return Err(crate::error::EngineError::InvalidModel("不支持的辅助索引布局".into()));
        }
        let mut aux = if offset_width == 8 { i64_at(data, offset_base + 4) } else { u32_at(data, offset_base + 4) as i64 };
        let aux_end = aux + aux_sizes.iter().map(|x| *x as i64).sum::<i64>();
        if aux < 0 || aux_end > data.len() as i64 {
            return Err(crate::error::EngineError::InvalidModel("辅助数据超出索引范围".into()));
        }
        let mut sample_index = 0usize;
        let mut entry = 0usize;
        for (chunk, chunk_offset) in offsets.iter().enumerate() {
            while entry + 1 < entries.len() && entries[entry + 1].0 <= chunk + 1 {
                entry += 1;
            }
            let count = entries[entry].1;
            if count > n - sample_index || entries[entry].0 > chunk + 1 {
                return Err(crate::error::EngineError::InvalidModel("样本与块数量不一致".into()));
            }
            let mut position = *chunk_offset;
            for _ in 0..count {
                let length = sizes[sample_index];
                let aux_size = aux_sizes[sample_index];
                if position < 0 || length <= 0 || position > i64::MAX - length || aux_size < 8 {
                    return Err(crate::error::EngineError::InvalidModel("样本索引异常".into()));
                }
                let mut iv = [0u8; 16];
                iv[..8].copy_from_slice(&data[aux as usize..aux as usize + 8]);
                if aux_size == 8 {
                    samples.push(Sample { start: position, end: position + length, iv, encrypted_offset: 0 });
                } else {
                    if aux_size < 10 {
                        return Err(crate::error::EngineError::InvalidModel("不支持的加密样本格式".into()));
                    }
                    let subs = ((data[aux as usize + 8] as usize) << 8) | data[aux as usize + 9] as usize;
                    if aux_size != 10 + subs * 6 {
                        return Err(crate::error::EngineError::InvalidModel("加密子样本索引异常".into()));
                    }
                    let mut offset = position;
                    let mut encrypted = 0i64;
                    for sub in 0..subs {
                        let at = aux as usize + 10 + sub * 6;
                        let clear = ((data[at] as i64) << 8) | data[at + 1] as i64;
                        let size = u32_at(data, at + 2) as i64;
                        offset += clear;
                        if offset + size > position + length {
                            return Err(crate::error::EngineError::InvalidModel("加密子样本越界".into()));
                        }
                        if size > 0 {
                            samples.push(Sample { start: offset, end: offset + size, iv, encrypted_offset: encrypted });
                        }
                        encrypted += size;
                        offset += size;
                    }
                    if offset != position + length {
                        return Err(crate::error::EngineError::InvalidModel("加密子样本长度异常".into()));
                    }
                }
                position += length;
                aux += aux_size as i64;
                sample_index += 1;
            }
        }
        if sample_index != n {
            return Err(crate::error::EngineError::InvalidModel("视频样本不完整".into()));
        }
        // Restore original codec from frma and neutralise sinf.
        let mut at = stbl.body;
        while at + 8 <= stbl.end {
            let sinf = match find_box(data, "sinf", at, stbl.end) {
                Some(b) => b,
                None => break,
            };
            let frma = find_box(data, "frma", sinf.body, sinf.end)
                .ok_or_else(|| crate::error::EngineError::InvalidModel("原始编码格式缺失".into()))?;
            if frma.body + 4 > frma.end {
                return Err(crate::error::EngineError::InvalidModel("原始编码格式无效".into()));
            }
            let original = &data[frma.body..frma.body + 4];
            let mut entry_at = sinf.start as i64 - 1;
            while entry_at >= stbl.body as i64 {
                let t = &data[entry_at as usize..entry_at as usize + 4];
                if t == b"encv" || t == b"enca" {
                    header[entry_at as usize..entry_at as usize + 4].copy_from_slice(original);
                    break;
                }
                entry_at -= 1;
            }
            header[sinf.start + 4..sinf.start + 8].copy_from_slice(b"free");
            for b in &mut header[sinf.body..sinf.end] {
                *b = 0;
            }
            at = sinf.end;
        }
    }
    if samples.is_empty() {
        return Err(crate::error::EngineError::InvalidModel("视频加密索引不可用".into()));
    }
    samples.sort_by_key(|s| s.start);
    if samples.windows(2).any(|w| w[0].end > w[1].start) {
        return Err(crate::error::EngineError::InvalidModel("视频样本重叠".into()));
    }
    Ok(Prepared { header, samples })
}

/// Expand an AES-128 key schedule for [`decrypt_into`].
///
/// Callers keep the result across windows so the 11-round key expansion is paid
/// once per stream instead of once per encrypted region (P3-7b).
pub fn cipher_for_key(key: &[u8; 16]) -> aes::Aes128 {
    aes::Aes128::new((&key[..]).into())
}

/// XOR `data` with the AES-128 CTR keystream for `counter`, skipping the first
/// `skip` keystream bytes (`skip < 16`).
///
/// Hand-rolled because `ctr::Ctr128BE` cannot be re-seeked: `Ctr::new` sets the
/// key and the counter together, so every region would re-run the key schedule.
/// CENC numbers the counter block as a 128-bit **big-endian** integer (RFC
/// 3686), hence the carry runs from the last byte backwards.
fn ctr_xor(cipher: &aes::Aes128, counter: &[u8; 16], skip: usize, data: &mut [u8]) {
    debug_assert!(
        skip < 16,
        "ctr_xor: skip must be < 16 (callers pass relative % 16); \
         a larger value would consume a whole keystream block",
    );
    let mut block = *counter;
    let mut at = 0usize;
    let mut discard = skip.min(16);
    while at < data.len() {
        let mut keystream = block;
        cipher.encrypt_block((&mut keystream).into());
        let take = (16 - discard).min(data.len() - at);
        for i in 0..take {
            data[at + i] ^= keystream[discard + i];
        }
        at += take;
        discard = 0;
        // counter += 1, big-endian.
        for byte in block.iter_mut().rev() {
            let (sum, carry) = byte.overflowing_add(1);
            *byte = sum;
            if !carry {
                break;
            }
        }
    }
}

/// Shared body of [`decrypt`] and [`decrypt_into`]: splice the patched clear
/// header over `buf`, then decrypt every CENC region overlapping the window.
fn patch_and_decrypt(
    buf: &mut [u8],
    start: i64,
    key: Option<&[u8; 16]>,
    prepared: &Prepared,
    cipher: Option<&aes::Aes128>,
) -> Result<(), crate::error::EngineError> {
    if start < 0 {
        return Err(crate::error::EngineError::InvalidModel("start<0".into()));
    }
    let end = start + buf.len() as i64;
    if start < prepared.header.len() as i64 {
        let from = start as usize;
        let to = (end as usize).min(prepared.header.len());
        buf[..to - from].copy_from_slice(&prepared.header[from..to]);
    }
    // A `None` key is a clear rendition: the header splice above is the whole
    // transform, exactly like the old `decrypt` early return.
    debug_assert_eq!(
        key.is_some(),
        cipher.is_some(),
        "decrypt_into: key and cipher must agree (see cipher_for_key); \
         a mismatch would silently leave ciphertext in place",
    );
    let (Some(_), Some(cipher)) = (key, cipher) else {
        return Ok(());
    };
    let samples = &prepared.samples;
    let mut low = 0usize;
    let mut high = samples.len();
    while low < high {
        let middle = (low + high) / 2;
        if samples[middle].end <= start {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    for sample in &samples[low..] {
        if sample.start >= end {
            break;
        }
        let begin = start.max(sample.start);
        let stop = end.min(sample.end);
        if begin >= stop {
            continue;
        }
        let relative = begin - sample.start + sample.encrypted_offset;
        let skip = (relative % 16) as usize;
        // counter = (iv + relative/16) mod 2^128, big-endian.
        let mut counter = [0u8; 16];
        let mut carry = (relative / 16) as u128;
        for i in (0..16).rev() {
            let sum = sample.iv[i] as u128 + (carry & 0xff);
            counter[i] = sum as u8;
            carry = (carry >> 8) + (sum >> 8);
        }
        let from = (begin - start) as usize;
        let to = (stop - start) as usize;
        // `prepare` proves the regions are sorted and disjoint, so decrypting
        // in place cannot read bytes another region already rewrote.
        ctr_xor(cipher, &counter, skip, &mut buf[from..to]);
    }
    Ok(())
}

/// Decrypt every CENC region of `buf` in place.
///
/// `buf` covers `start..start + buf.len()`; `cipher` must be the key schedule
/// for `key` (see [`cipher_for_key`]) and is `None` exactly when `key` is.
///
/// The patched header is spliced in regardless of `key`: the old [`decrypt`]
/// did the splice before its clear-rendition early return, and a caller that
/// passes `None` must see the same bytes.
pub fn decrypt_into(
    buf: &mut [u8],
    start: i64,
    key: Option<&[u8; 16]>,
    prepared: &Prepared,
    cipher: Option<&aes::Aes128>,
) -> Result<(), crate::error::EngineError> {
    patch_and_decrypt(buf, start, key, prepared, cipher)
}

/// Port of `MediaCrypto.decrypt`.
pub fn decrypt(
    data: &[u8],
    start: i64,
    key: Option<&[u8; 16]>,
    prepared: &Prepared,
) -> Result<Vec<u8>, crate::error::EngineError> {
    let mut result = data.to_vec();
    let cipher = key.map(cipher_for_key);
    patch_and_decrypt(&mut result, start, key, prepared, cipher.as_ref())?;
    Ok(result)
}

/// Encrypt helper (test-only inverse of decrypt_url's CBC stage).
pub fn encrypt_url_for_test(url: &str, seed: &[u8]) -> Vec<u8> {
    let constants = hex_decode(
        "4dd4c2e6b83162090e52b3c7a6733ba41cb2462b829ab58a196b39db57177524f49baf7f08e8d68d26a72e37c1a95a2f1f05a51892aef2949732b62a38aadd58",
    );
    let h = sha512(&[sha512(seed).to_vec(), constants].concat());
    let mut buf = url.as_bytes().to_vec();
    let orig = buf.len();
    buf.resize(orig + 16 - orig % 16, 0);
    let msg_len = buf.len();
    let ct = CbcEnc::new((&h[..16]).into(), (&h[16..32]).into())
        .encrypt_padded_mut::<NoPadding>(&mut buf, msg_len)
        .unwrap()
        .to_vec();
    let mut out = vec![0xa8u8, 0, 1, 0];
    out.extend_from_slice(&ct);
    out
}

/// AES-CTR helper exposed for tests.
pub fn aes_ctr_for_test(key: &[u8; 16], iv: &[u8; 16], data: &mut [u8]) {
    ctr_xor(&cipher_for_key(key), iv, 0, data);
}