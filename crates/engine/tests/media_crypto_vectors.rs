// SPDX-License-Identifier: GPL-3.0-only
// Task 3 verification: Spade URL crypto + MP4 CENC AES-CTR sample decryption.

use redfruit_engine::crypto::hex_decode;
use redfruit_engine::crypto::media_crypto::{
    aes_ctr_for_test, decrypt, decrypt_url, derive_key, encrypt_url_for_test, prepare, Prepared,
    Sample, MAX_MOOV_BYTES,
};

#[test]
fn decrypt_url_round_trips_and_rejects_bad_header() {
    let seed = b"0123456789abcdef0123456789abcdef";
    let url = "https://v.example.test/a/b/c.mp4?tok=abc123&x=1";
    let blob = encrypt_url_for_test(url, seed);
    let out = decrypt_url(&redfruit_engine::crypto::b64_encode(&blob), seed).unwrap();
    assert_eq!(url, out);

    // Bad magic/header must error, never Ok.
    let bad = [0u8, 0, 2, 0];
    assert!(decrypt_url(&redfruit_engine::crypto::b64_encode(&bad), seed).is_err());
}

#[test]
fn derive_key_rejects_short_input() {
    // Too-short payloads must error, never panic/Ok.
    assert!(derive_key(&redfruit_engine::crypto::b64_encode(&[1u8, 2])).is_err());
}

#[test]
fn cenc_ctr_sample_decryption_matches_aes_ctr() {
    // One 32-byte sample encrypted with AES-CTR; decrypt() must recover plaintext.
    let key = [0x11u8; 16];
    let iv = [0x22u8; 16];
    let plaintext: Vec<u8> = (0..32u8).collect();
    let mut ct = plaintext.clone();
    aes_ctr_for_test(&key, &iv, &mut ct);

    let prepared = Prepared {
        header: Vec::new(),
        samples: vec![Sample { start: 0, end: 32, iv, encrypted_offset: 0 }],
    };
    let out = decrypt(&ct, 0, Some(&key), &prepared).unwrap();
    assert_eq!(plaintext, out);
}

#[test]
fn cenc_partial_window_and_offset() {
    // Decrypt a 16-byte window starting mid-sample (skip != 0 path).
    let key = [0x33u8; 16];
    let iv = [0x44u8; 16];
    let plaintext: Vec<u8> = (0..64u8).collect();
    let mut ct = plaintext.clone();
    aes_ctr_for_test(&key, &iv, &mut ct);
    let prepared = Prepared {
        header: Vec::new(),
        samples: vec![Sample { start: 0, end: 64, iv, encrypted_offset: 0 }],
    };
    // window [5..21)
    let out = decrypt(&ct[5..21], 5, Some(&key), &prepared).unwrap();
    assert_eq!(&plaintext[5..21], &out[..]);
}

#[test]
fn null_key_returns_copy_and_header_is_spliced() {
    let prepared = Prepared { header: vec![1, 2, 3, 4], samples: vec![] };
    let out = decrypt(&[9, 9, 9, 9], 0, None, &prepared).unwrap();
    assert_eq!(vec![1, 2, 3, 4], out);
}

// ---------------------------------------------------------------------------
// Spec Task 3 mandatory cases (Phase 1 §Task 3, lines 164-171)
// ---------------------------------------------------------------------------

fn u16b(n: u16) -> [u8; 2] {
    n.to_be_bytes()
}

fn u32b(n: u32) -> [u8; 4] {
    n.to_be_bytes()
}

fn bx(t: &[u8; 4], body: &[u8]) -> Vec<u8> {
    let mut v = Vec::with_capacity(8 + body.len());
    v.extend_from_slice(&u32b((8 + body.len()) as u32));
    v.extend_from_slice(t);
    v.extend_from_slice(body);
    v
}

fn type_pos(data: &[u8], ty: &[u8; 4]) -> usize {
    data.windows(4)
        .position(|w| w == ty)
        .unwrap_or_else(|| panic!("box type {:?} present", String::from_utf8_lossy(ty)))
}

fn contains(hay: &[u8], needle: &[u8]) -> bool {
    hay.windows(needle.len()).any(|w| w == needle)
}

/// `senc`-shaped sample auxiliary info: 8-byte IV, optional subsample table.
fn aux_info(iv8: &[u8; 8], subs: &[(u16, u32)]) -> Vec<u8> {
    let mut v = iv8.to_vec();
    if !subs.is_empty() {
        v.extend_from_slice(&u16b(subs.len() as u16));
        for (clear, encrypted) in subs {
            v.extend_from_slice(&u16b(*clear));
            v.extend_from_slice(&u32b(*encrypted));
        }
    }
    v
}

/// Minimal `ftyp`/`moov`/`stbl`/`mdat` file: one `encv` sample entry whose
/// `sinf`/`frma` names `codec`, one sample, and the given auxiliary info.
fn build_mp4(codec: &[u8; 4], sample: &[u8], aux: &[u8], chunk: u32, aux_at: u32) -> Vec<u8> {
    let mut entry = Vec::new();
    entry.extend_from_slice(&[0u8; 6]); // reserved
    entry.extend_from_slice(&u16b(1)); // data_reference_index
    entry.extend_from_slice(&[0u8; 16]); // pre_defined / reserved
    entry.extend_from_slice(&u16b(640)); // width
    entry.extend_from_slice(&u16b(360)); // height
    entry.extend_from_slice(&[0u8; 14]); // resolutions / frame_count
    entry.extend_from_slice(&[0u8; 32]); // compressorname
    entry.extend_from_slice(&u16b(24)); // depth
    entry.extend_from_slice(&[0xff, 0xff]); // pre_defined
    entry.extend_from_slice(&bx(b"avcC", &[1, 2, 3, 4]));
    let mut sinf_body = Vec::new();
    sinf_body.extend_from_slice(&bx(b"frma", codec));
    sinf_body.extend_from_slice(&bx(b"schm", b"cenc\0\0\x01\0"));
    sinf_body.extend_from_slice(&bx(b"tenc", &[0u8; 12]));
    entry.extend_from_slice(&bx(b"sinf", &sinf_body));
    let encv = bx(b"encv", &entry);

    let mut stsd_body = vec![0u8, 0, 0, 0];
    stsd_body.extend_from_slice(&u32b(1));
    stsd_body.extend_from_slice(&encv);

    let mut stsc_body = vec![0u8, 0, 0, 0];
    stsc_body.extend_from_slice(&u32b(1));
    stsc_body.extend_from_slice(&u32b(1));
    stsc_body.extend_from_slice(&u32b(1));
    stsc_body.extend_from_slice(&u32b(1));

    let mut stsz_body = vec![0u8, 0, 0, 0];
    stsz_body.extend_from_slice(&u32b(sample.len() as u32));
    stsz_body.extend_from_slice(&u32b(1));

    let mut stco_body = vec![0u8, 0, 0, 0];
    stco_body.extend_from_slice(&u32b(1));
    stco_body.extend_from_slice(&u32b(chunk));

    let mut saiz_body = vec![0u8, 0, 0, 0];
    saiz_body.push(aux.len() as u8);
    saiz_body.extend_from_slice(&u32b(1));

    let mut saio_body = vec![0u8, 0, 0, 0];
    saio_body.extend_from_slice(&u32b(1));
    saio_body.extend_from_slice(&u32b(aux_at));

    let mut stbl = Vec::new();
    for body in [
        bx(b"stsd", &stsd_body),
        bx(b"stts", &[0u8; 8]),
        bx(b"stsc", &stsc_body),
        bx(b"stsz", &stsz_body),
        bx(b"stco", &stco_body),
        bx(b"saiz", &saiz_body),
        bx(b"saio", &saio_body),
        bx(b"senc", aux),
    ] {
        stbl.extend_from_slice(&body);
    }

    let mut file = bx(b"ftyp", b"isom\0\0\0\0");
    file.extend_from_slice(&bx(b"moov", &bx(b"trak", &bx(b"stbl", &stbl))));
    file.extend_from_slice(&bx(b"mdat", sample));
    file
}

/// Builds the file twice so `stco`/`saio` carry the real absolute offsets.
fn mp4_with(codec: &[u8; 4], sample: &[u8], aux: &[u8]) -> (Vec<u8>, usize) {
    let probe = build_mp4(codec, sample, aux, 0, 0);
    let chunk = probe.len() - sample.len();
    let aux_at = type_pos(&probe, b"senc") + 4;
    (build_mp4(codec, sample, aux, chunk as u32, aux_at as u32), chunk)
}

/// NIST SP 800-38A F.5.1 CTR-AES128 vectors; the counter block is the IV.
const NIST_KEY: &str = "2b7e151628aed2a6abf7158809cf4f3c";
const NIST_IV: &str = "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff";
const NIST_PLAINTEXT: &str = concat!(
    "6bc1bee22e409f96e93d7e117393172a",
    "ae2d8a571e03ac9c9eb76fac45af8e51",
    "30c81c46a35ce411e5fbc1191a0a52ef",
    "f69f2445df4f9b17ad2b417be66c3710",
);
const NIST_CIPHERTEXT: &str = concat!(
    "874d6191b620e3261bef6864990db6ce",
    "9806f66b7970fdff8617187bb9fffdff",
    "5ae4df3edbd5d35e5b4f09020db03eab",
    "1e031dda2fbe03d1792170a0f3009cee",
);

fn fixed<const N: usize>(hex: &str) -> [u8; N] {
    hex_decode(hex).try_into().unwrap()
}

#[test]
fn nist_ctr_vectors_across_every_unaligned_range() {
    let key: [u8; 16] = fixed(NIST_KEY);
    let iv: [u8; 16] = fixed(NIST_IV);
    let plaintext: [u8; 64] = fixed(NIST_PLAINTEXT);
    let ciphertext: [u8; 64] = fixed(NIST_CIPHERTEXT);

    // Counter block starts at the IV, so the whole-block transform is NIST F.5.1.
    let mut whole = plaintext;
    aes_ctr_for_test(&key, &iv, &mut whole);
    assert_eq!(ciphertext, whole, "NIST F.5.1 CTR-AES128 keystream");

    let prepared = Prepared {
        header: Vec::new(),
        samples: vec![Sample { start: 0, end: 64, iv, encrypted_offset: 0 }],
    };
    for start in 0..=64usize {
        for end in start..=64usize {
            let out = decrypt(&ciphertext[start..end], start as i64, Some(&key), &prepared).unwrap();
            assert_eq!(
                &plaintext[start..end],
                &out[..],
                "unaligned range {start}..{end} must decrypt to the NIST plaintext"
            );
        }
    }

    // An AES-CTR window must not depend on how the call is chunked.
    let split = decrypt(&ciphertext[7..45], 7, Some(&key), &prepared).unwrap();
    let mut stitched = decrypt(&ciphertext[7..20], 7, Some(&key), &prepared).unwrap();
    stitched.extend_from_slice(&decrypt(&ciphertext[20..45], 20, Some(&key), &prepared).unwrap());
    assert_eq!(split, stitched);
}

#[test]
fn subsamples_preserve_clear_bytes_and_continue_ctr_offset() {
    let key = [0x11u8; 16];
    let iv8 = [0x00u8, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77];
    let mut iv = [0u8; 16];
    iv[..8].copy_from_slice(&iv8);

    // clear 4 | encrypted 8 | clear 4 | encrypted 16
    let subs = [(4u16, 8u32), (4, 16)];
    let total = 4 + 8 + 4 + 16;
    let aux = aux_info(&iv8, &subs);
    let plaintext: Vec<u8> = (0..total as u8).map(|i| 0x40 + i).collect();

    // Independent AES-CTR keystream over the 24 encrypted bytes: the counter
    // must run continuously across the subsample boundary.
    let mut keystream = vec![0u8; 8 + 16];
    aes_ctr_for_test(&key, &iv, &mut keystream);
    let mut wire = plaintext.clone();
    for (range, at) in [((4usize, 12usize), 0usize), ((16, 32), 8)] {
        for (i, idx) in (range.0..range.1).enumerate() {
            wire[idx] = plaintext[idx] ^ keystream[at + i];
        }
    }

    let (file, chunk) = mp4_with(b"avc1", &wire, &aux);
    let prepared = prepare(&file, Some(&key)).unwrap();
    assert_eq!(2, prepared.samples.len(), "one sample per encrypted subsample");
    assert_eq!((chunk + 4) as i64, prepared.samples[0].start);
    assert_eq!((chunk + 12) as i64, prepared.samples[0].end);
    assert_eq!(0, prepared.samples[0].encrypted_offset);
    assert_eq!((chunk + 16) as i64, prepared.samples[1].start);
    assert_eq!((chunk + 32) as i64, prepared.samples[1].end);
    assert_eq!(8, prepared.samples[1].encrypted_offset);

    let window = &file[chunk..chunk + total];
    // Clear bytes are carried verbatim on the wire.
    assert_eq!(&plaintext[0..4], &window[0..4]);
    assert_eq!(&plaintext[12..16], &window[12..16]);

    let out = decrypt(window, chunk as i64, Some(&key), &prepared).unwrap();
    assert_eq!(plaintext, out);

    // Restarting the counter at every subsample would corrupt the tail.
    let mut restarted = prepared.clone();
    for sample in &mut restarted.samples {
        sample.encrypted_offset = 0;
    }
    let bad = decrypt(window, chunk as i64, Some(&key), &restarted).unwrap();
    assert_eq!(&plaintext[..16], &bad[..16]);
    assert_ne!(plaintext, bad);
}

#[test]
fn header_restores_original_avc_and_hevc_codec_boxes() {
    let key = [0x22u8; 16];
    let iv8 = [0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10, 0x11];
    let mut iv = [0u8; 16];
    iv[..8].copy_from_slice(&iv8);
    for codec in [b"avc1", b"hvc1"] {
        let aux = aux_info(&iv8, &[]);
        let sample: Vec<u8> = (0..16u8).collect();
        let (file, chunk) = mp4_with(codec, &sample, &aux);
        let encv = type_pos(&file, b"encv");
        let sinf = type_pos(&file, b"sinf");
        let sinf_end = sinf - 4 + u32::from_be_bytes(file[sinf - 4..sinf].try_into().unwrap()) as usize;

        let prepared = prepare(&file, Some(&key)).unwrap();
        assert_eq!(codec, &prepared.header[encv..encv + 4], "sample entry restored");
        assert!(!contains(&prepared.header, b"encv"), "no encrypted entry type");
        assert!(!contains(&prepared.header, b"sinf"), "sinf type neutralised");
        assert_eq!(b"free", &prepared.header[sinf - 4 + 4..sinf + 4]);
        assert!(
            prepared.header[sinf + 4..sinf_end].iter().all(|b| *b == 0),
            "sinf body zeroed so Media3 never selects platform DRM"
        );
        assert_eq!(1, prepared.samples.len());
        assert_eq!(chunk as i64, prepared.samples[0].start);

        // Whole-sample encryption: the wire bytes are the AES-CTR ciphertext.
        let mut expected = sample.clone();
        aes_ctr_for_test(&key, &iv, &mut expected);
        let out = decrypt(&file[chunk..chunk + 16], chunk as i64, Some(&key), &prepared).unwrap();
        assert_eq!(expected, out);
        // The moov length is unchanged by the patch, so stco offsets stay valid.
        assert_eq!(type_pos(&file, b"moov"), type_pos(&prepared.header, b"moov"));
    }
}

#[test]
fn prepare_excludes_encrypted_mdat_bytes_from_clear_header() {
    let key = [0x22u8; 16];
    let iv8 = [0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10, 0x11];
    let mut iv = [0u8; 16];
    iv[..8].copy_from_slice(&iv8);
    let aux = aux_info(&iv8, &[]);
    let plaintext: Vec<u8> = (0..32u8).collect();
    let mut wire = plaintext.clone();
    aes_ctr_for_test(&key, &iv, &mut wire);
    let (file, chunk) = mp4_with(b"hvc1", &wire, &aux);
    let mdat_start = type_pos(&file, b"mdat") - 4;

    let prepared = prepare(&file, Some(&key)).unwrap();
    assert!(prepared.samples[0].start < file.len() as i64);
    assert_eq!(mdat_start, prepared.header.len());
    assert!(prepared.header.len() as i64 <= prepared.samples[0].start);

    let out = decrypt(&file[chunk..], chunk as i64, Some(&key), &prepared).unwrap();
    assert_eq!(plaintext, out);
}

#[test]
fn truncated_auxiliary_data_fails_closed() {
    let key = [0x33u8; 16];
    let iv8 = [0x0a; 8];
    let aux = aux_info(&iv8, &[(2, 6)]);
    let sample = vec![0u8; 8];
    let (file, _chunk) = mp4_with(b"avc1", &sample, &aux);
    assert!(prepare(&file, Some(&key)).is_ok(), "baseline file parses");

    let mut failures: Vec<(&str, Vec<u8>)> = Vec::new();

    // 1) saio points past the end of the buffer.
    let saio = type_pos(&file, b"saio");
    let mut bad = file.clone();
    bad[saio + 12..saio + 16].copy_from_slice(&u32b(file.len() as u32 - 2));
    failures.push(("saio offset past end", bad));

    // 2) saiz truncated to a bare header (no version/flags).
    let mut bad = file.clone();
    let saiz_box = type_pos(&file, b"saiz") - 4;
    bad[saiz_box..saiz_box + 4].copy_from_slice(&u32b(8));
    failures.push(("saiz truncated", bad));

    // 3) saio truncated to a bare header.
    let mut bad = file.clone();
    let saio_box = type_pos(&file, b"saio") - 4;
    bad[saio_box..saio_box + 4].copy_from_slice(&u32b(8));
    failures.push(("saio truncated", bad));

    // 4) senc/aux bytes cut out of the buffer.
    let cut = type_pos(&file, b"senc") + 4 + 4;
    failures.push(("senc truncated", file[..cut].to_vec()));

    // 5) moov itself truncated.
    let moov = type_pos(&file, b"moov") - 4;
    failures.push(("moov truncated", file[..moov + 24].to_vec()));

    for (what, bytes) in failures {
        let err = prepare(&bytes, Some(&key)).expect_err(what);
        assert!(!format!("{err}").is_empty(), "{what} must report a typed error");
    }
}

#[test]
fn oversized_moov_rejected_before_allocation() {
    assert_eq!(16 * 1024 * 1024, MAX_MOOV_BYTES);
    let key = [0x44u8; 16];

    // Tiny buffer whose moov only *declares* 16 MiB + 1: rejected from the
    // header alone, before the patched-header copy is allocated.
    let mut buf = bx(b"ftyp", b"isom\0\0\0\0");
    buf.extend_from_slice(&u32b(1)); // size == 1 -> 64-bit largesize
    buf.extend_from_slice(b"moov");
    buf.extend_from_slice(&(MAX_MOOV_BYTES as u64 + 1).to_be_bytes());
    buf.extend_from_slice(&[0u8; 16]);
    assert_eq!(16, type_pos(&buf, b"moov") - 4);
    let err = prepare(&buf, Some(&key)).expect_err("oversized largesize moov");
    assert!(format!("{err}").contains("视频索引过大"), "{err}");

    // Same guard for the 32-bit size field.
    let mut buf = bx(b"ftyp", b"isom\0\0\0\0");
    let at = buf.len();
    buf.extend_from_slice(&u32b(0x0200_0000)); // 32 MiB
    buf.extend_from_slice(b"moov");
    buf.extend_from_slice(&[0u8; 16]);
    assert_eq!(at, type_pos(&buf, b"moov") - 4);
    let err = prepare(&buf, Some(&key)).expect_err("oversized 32-bit moov");
    assert!(format!("{err}").contains("视频索引过大"), "{err}");

    // A file that fits the limit still parses, so the guard is not over-broad.
    let aux = aux_info(&[0x05; 8], &[]);
    let (file, _chunk) = mp4_with(b"avc1", &[0u8; 16], &aux);
    assert!(prepare(&file, Some(&key)).is_ok());

    // Declaring the limit exactly passes the size guard (the box reader then
    // rejects it because it exceeds the buffer), proving the guard's boundary.
    let mut exact = file.clone();
    let moov = type_pos(&exact, b"moov") - 4;
    exact[moov..moov + 4].copy_from_slice(&u32b(MAX_MOOV_BYTES as u32));
    let err = prepare(&exact, Some(&key)).expect_err("moov larger than buffer");
    assert!(!format!("{err}").contains("视频索引过大"), "{err}");

    // Empty input fails closed instead of panicking.
    assert!(prepare(&[], Some(&key)).is_err());
}