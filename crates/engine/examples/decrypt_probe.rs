// Temporary diagnostic: decrypt a downloaded CENC MP4 with the engine's
// media_crypto and dump per-track sample statistics.
use redfruit_engine::crypto::media_crypto::{decrypt, prepare};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let input = &args[1];
    let key_hex = &args[2];
    let output = &args[3];

    let data = std::fs::read(input).expect("read input");
    let key_vec = {
        let mut out = Vec::new();
        let bytes = key_hex.as_bytes();
        for pair in bytes.chunks(2) {
            let s = std::str::from_utf8(pair).unwrap();
            out.push(u8::from_str_radix(s, 16).unwrap());
        }
        out
    };
    let key: [u8; 16] = key_vec.as_slice().try_into().expect("16-byte key");

    let prepared = prepare(&data, Some(&key)).expect("prepare");
    eprintln!(
        "header={} bytes, samples={} ranges",
        prepared.header.len(),
        prepared.samples.len()
    );
    let first = prepared.samples.first().unwrap();
    let last = prepared.samples.last().unwrap();
    eprintln!(
        "first sample {}..{} iv={} enc_off={}",
        first.start,
        first.end,
        hex(&first.iv),
        first.encrypted_offset
    );
    eprintln!(
        "last sample {}..{} iv={}",
        last.start,
        last.end,
        hex(&last.iv)
    );

    let clear = decrypt(&data, 0, Some(&key), &prepared).expect("decrypt");
    std::fs::write(output, &clear).expect("write output");
    eprintln!("wrote {} bytes to {}", clear.len(), output);
    eprint!("{}", nal_report(&clear, &prepared));
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

/// Count 4-byte-length-prefixed NAL units on the first few video samples and
/// report their types; a wrong key yields absurd lengths / no valid types.
fn nal_report(data: &[u8], prepared: &redfruit_engine::crypto::media_crypto::Prepared) -> String {
    use std::collections::BTreeMap;
    let mut hist: BTreeMap<u8, usize> = BTreeMap::new();
    let mut bad = 0usize;
    let mut checked = 0usize;
    for sample in prepared.samples.iter().take(64) {
        let s = sample.start as usize;
        let e = sample.end as usize;
        if e > data.len() {
            continue;
        }
        checked += 1;
        let mut at = s;
        while at + 4 <= e {
            let len = u32::from_be_bytes([data[at], data[at + 1], data[at + 2], data[at + 3]]) as usize;
            if len == 0 || at + 4 + len > e {
                bad += 1;
                break;
            }
            let hdr = data[at + 4];
            let nal_type = (hdr >> 1) & 0x3f;
            *hist.entry(nal_type).or_default() += 1;
            at += 4 + len;
        }
    }
    format!("decoded-samples={checked} bad-length-prefix={bad} nal-types={hist:?}\n")
}
