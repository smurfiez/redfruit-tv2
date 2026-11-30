// SPDX-License-Identifier: GPL-3.0-only
// Task 3 verification: Spade URL crypto + MP4 CENC AES-CTR sample decryption.

use redfruit_engine::crypto::media_crypto::{
    aes_ctr_for_test, decrypt, decrypt_url, derive_key, encrypt_url_for_test, Prepared, Sample,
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