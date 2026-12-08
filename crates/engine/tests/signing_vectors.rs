// SPDX-License-Identifier: GPL-3.0-only
// Task 2 verification: all 6 golden signing fixture suites + regressions.
// Fixtures are the ground truth; any disagreement is a port bug.

use redfruit_engine::crypto::aes_v3::AesV3;
use redfruit_engine::crypto::comment_signature::CommentSignature;
use redfruit_engine::crypto::player_signature::PlayerSignature;
use redfruit_engine::crypto::signer_v3::V3Signer;
use redfruit_engine::crypto::signer_v5::V5Signer;
use redfruit_engine::crypto::V5_FIELD21;
use redfruit_engine::crypto::{b64_decode, hex_decode, hex_encode, md5, sm3, vendor_device};
use serde_json::Value;

fn load(name: &str) -> Value {
    let path = format!("{}/tests/fixtures/{}", env!("CARGO_MANIFEST_DIR"), name);
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

fn hex(b: &[u8]) -> String {
    hex_encode(b)
}

// --- signing-v5-f13.json: all 32 timestamp rotation classes -----------------
#[test]
fn v5_f13_matches_all_32_timestamp_classes() {
    let rows = load("signing-v5-f13.json");
    let arr = rows.as_array().unwrap();
    assert_eq!(32, arr.len());
    let signer = V5Signer::new(
        Box::new(|| 0),
        vendor_device(),
        Box::new(|| 0.5),
        "synthetic".to_string(),
    );
    for (i, row) in arr.iter().enumerate() {
        let ts = row["ts"].as_i64().unwrap() as i32;
        let q = hex_decode(row["query"].as_str().unwrap());
        let b = hex_decode(row["body"].as_str().unwrap());
        let result = signer.hash_f13(&q, &b, ts);
        assert_eq!(row["digest"].as_str().unwrap(), hex(&result[..16]), "timestamp class {i}");
        assert_eq!(20, result.len());
        assert_eq!(0x24, result[16] & 0x24);
    }
}

// --- signing-v5-carrier.json: exact carrier seal across 4 ts variants -------
#[test]
fn v5_carrier_matches_all_four_timestamp_variants() {
    let rows = load("signing-v5-carrier.json");
    for (i, row) in rows.as_array().unwrap().iter().enumerate() {
        let ts = row["ts"].as_i64().unwrap() as i32;
        let key = hex_decode(row["key"].as_str().unwrap());
        let source = hex_decode(row["source"].as_str().unwrap());
        let iv = hex_decode(row["iv"].as_str().unwrap());
        let enc = AesV3::new(&key, ts, true).encrypt(&source, &iv);
        assert_eq!(row["encrypted"].as_str().unwrap(), hex(&enc), "carrier variant {i}");
    }
}

// --- signing-v5-playback-312.json + envelope.json: exact x-medusa ----------
//
// `signing-v5-playback-312.json` predates PR #122 and therefore carries the
// earlier `medusaV5` envelope: 14 `env.device` fields, the bare process nonce
// and no `f16`, with wire field 21 = 312 (Kotlin `SIGNING_V5.md`, "Medusa
// device envelope completeness", 2026-11-25). `signing-v5-playback-
// envelope.json` is the same request resealed with the reviewed 36-field
// envelope and the upstream `0.16.30` wire values (field 21 = 369, eight
// zero flag bytes).
fn check_playback_fixture(name: &str, legacy_envelope: bool, field21: i64) {
    let fx = load(name);
    let order = fx["queryOrder"].as_array().unwrap();
    let vals = fx["identity"].as_object().unwrap();
    let identity: Vec<(String, String)> = order
        .iter()
        .map(|k| {
            let key = k.as_str().unwrap();
            (key.to_string(), vals[key].as_str().unwrap().to_string())
        })
        .collect();
    let body = b64_decode(fx["body"].as_str().unwrap());
    let signer = if legacy_envelope {
        V5Signer::new_legacy(
            Box::new(|| 1_800_000_000_000),
            identity.clone(),
            Box::new(|| 0.5),
            "synthetic".to_string(),
        )
        .with_v5_field21(field21)
    } else {
        V5Signer::new(
            Box::new(|| 1_800_000_000_000),
            identity.clone(),
            Box::new(|| 0.5),
            "synthetic".to_string(),
        )
        .with_v5_field21(field21)
    };
    let req = signer.sign_playback("https://example.test/model", &identity, Some(&body), 1_800_000_000_000);
    assert_eq!(fx["url"].as_str().unwrap(), req.url, "{name} url");
    let expected = fx["headers"].as_object().unwrap();
    let got: std::collections::BTreeMap<String, String> = req
        .headers
        .iter()
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    assert_eq!(
        expected.keys().cloned().collect::<std::collections::BTreeSet<_>>(),
        got.keys().cloned().collect::<std::collections::BTreeSet<_>>(),
        "{name} header key set"
    );
    for (k, v) in expected {
        assert_eq!(v.as_str().unwrap(), got[k], "{name} header {k}");
    }
}

#[test]
fn v5_playback_312_matches_exact_medusa() {
    // Wire field 21 = 312 must survive byte-for-byte in the legacy envelope.
    check_playback_fixture("signing-v5-playback-312.json", true, 312);
}

#[test]
fn v5_playback_envelope_matches_exact_medusa() {
    // Passing `V5_FIELD21` (369) through the override is a deliberate
    // default-value pass: this fixture is the 369/zero-flags wire oracle.
    check_playback_fixture("signing-v5-playback-envelope.json", false, V5_FIELD21);
}

// --- regression: the in-place `_rticket` splice -----------------------------
//
// The playback fixtures build their identity WITHOUT an `_rticket` slot, so
// they only pin the append mode. Production playback sends the slot empty
// (`query_playback_v5` emits `_rticket=` mid-map), which takes `set_ticket`'s
// in-place branch: the ticket must be minted into the slot's position and
// every later pair must stay behind it, in order.
#[test]
fn v5_playback_empty_rticket_slot_mints_in_place_and_keeps_pair_order() {
    let fx = load("signing-v5-playback-312.json");
    let order = fx["queryOrder"].as_array().unwrap();
    let vals = fx["identity"].as_object().unwrap();
    let mut identity: Vec<(String, String)> = order
        .iter()
        .map(|k| (k.as_str().unwrap().to_string(), vals[k.as_str().unwrap()].to_string()))
        .collect();
    // Insert the empty slot after `iid` (index 1): mid-map, not appended.
    identity.insert(2, ("_rticket".to_string(), String::new()));
    let body = b64_decode(fx["body"].as_str().unwrap());

    let signer = V5Signer::new(
        Box::new(|| 1_800_000_000_000),
        identity.clone(),
        Box::new(|| 0.5),
        "synthetic".to_string(),
    )
    .with_v5_field21(312);
    let req = signer.sign_playback(
        "https://example.test/model",
        &identity,
        Some(&body),
        1_800_000_000_000,
    );
    let url = req.url.clone();
    let headers = req.headers.clone();

    let query = url.split_once('?').unwrap().1;
    let pairs: Vec<&str> = query.split('&').collect();
    // The slot keeps its position; the tail pairs keep their fixture order.
    assert_eq!(pairs[2], "_rticket=1800000000003", "slot pair stays mid-map");
    assert_eq!(
        &pairs[3..],
        &[
            "cdid=%22synthetic%22",
            "version_name=%227.4.5.32%22",
            "channel=%22update_64%22",
            "os_version=%2216%22",
            "device_type=%22TestTV%22",
        ],
        "pairs after the slot must not be reordered or dropped"
    );
    // The ticket digits reach both the URL slot and the header, and sit inside
    // the 1024-candidate window above the clock.
    let digits = &pairs[2]["_rticket=".len()..];
    let ticket: i64 = digits.parse().expect("ticket digits in URL");
    assert!(
        (1_800_000_000_000..1_800_000_001_024).contains(&ticket),
        "ticket {ticket} outside the candidate window"
    );
    // Production playback is `mobile_v5`, which retains only the khronos /
    // helios / medusa headers (plus the body pair), so the ticket travels in
    // the URL slot only — assert the retained set rather than a stripped one.
    let names: std::collections::BTreeSet<&str> =
        headers.iter().map(|(k, _)| k.as_str()).collect();
    assert_eq!(
        names,
        ["Content-Type", "x-ss-stub", "x-helios", "x-khronos", "x-medusa"]
            .into_iter()
            .collect(),
        "mobile_v5 playback header set"
    );
    assert_eq!(
        headers
            .iter()
            .find(|(k, _)| k == "x-khronos")
            .map(|(_, v)| v.as_str()),
        Some("1800000000"),
        "x-khronos is the ticket's second timestamp"
    );

    // Determinism: the same clock must reproduce the byte-identical URL.
    let again = signer.sign_playback(
        "https://example.test/model",
        &identity,
        Some(&body),
        1_800_000_000_000,
    );
    assert_eq!(url, again.url, "in-place splice must be deterministic");
}

// --- regression: the production envelope pins field 21 = 369 ---------------
//
// The envelope fixture above seals the full 36-field shape byte-for-byte
// (field 21 = 369, eight zero flag bytes); this pins the constants feeding it.
#[test]
fn v5_field21_defaults_to_369_and_the_override_reaches_the_wire() {
    assert_eq!(369, V5_FIELD21);
    let vals: Vec<(String, String)> = vec![
        ("device_id".to_string(), "123".to_string()),
        ("iid".to_string(), "456".to_string()),
    ];
    let medusa = |field21: Option<i64>| {
        let signer = V5Signer::new(
            Box::new(|| 1_800_000_000_000),
            vals.clone(),
            Box::new(|| 0.5),
            "synthetic".to_string(),
        );
        let signer = match field21 {
            Some(value) => signer.with_v5_field21(value),
            None => signer,
        };
        signer
            .sign_playback(
                "https://example.test/model",
                &vals,
                Some(b"{}"),
                1_800_000_000_000,
            )
            .header("x-medusa")
            .expect("x-medusa")
            .to_string()
    };
    // The default signer already emits 369: passing it through the override
    // must be a no-op.
    assert_eq!(medusa(None), medusa(Some(V5_FIELD21)));
    // A different field 21 value must change the sealed envelope bytes.
    assert_ne!(medusa(None), medusa(Some(312)));
}

// --- signing.json: every row hash/gorgon/helios/medusa byte-for-byte --------
#[test]
fn v3_signing_matches_every_row() {
    let rows = load("signing.json");
    for (i, row) in rows.as_array().unwrap().iter().enumerate() {
        let ts = row["ts"].as_i64().unwrap() as i32;
        let url = row["url"].as_str().unwrap();
        let query = url.split_once('?').map(|x| x.1).unwrap_or(url);
        let body: Option<Vec<u8>> = if row["body"].is_null() {
            None
        } else {
            Some(row["body"].as_str().unwrap().as_bytes().to_vec())
        };
        let mut seed: u64 = 17;
        let signer = V3Signer::new(
            Box::new(move || (ts as i64) * 1000),
            vendor_device(),
            Box::new(move || {
                seed = (seed.wrapping_mul(1664525).wrapping_add(1013904223)) & 0xffff_ffff;
                seed as f64 / 4294967296.0
            }),
            row["nonce"].as_str().unwrap().to_string(),
        );
        assert_eq!(0, signer.branch(query, body.as_deref(), ts), "branch {i}");
        let body_md5 = body.as_deref().map(md5).unwrap_or([0u8; 16]);
        let h = signer.hash_f13(&sm3(query.as_bytes()), &body_md5, ts);
        assert_eq!(row["hash"].as_str().unwrap(), hex(&h), "hash {i}");
        assert_eq!(
            row["gorgon"].as_str().unwrap(),
            signer.gorgon(query, body.as_deref(), ts, 42131),
            "gorgon {i}"
        );
        assert_eq!(row["helios"].as_str().unwrap(), signer.helios(ts), "helios {i}");
        assert_eq!(
            row["medusa"].as_str().unwrap(),
            signer.medusa(url, body.as_deref(), ts, None),
            "medusa {i}"
        );
    }
}

// --- player-signing.json: X-Argus/Gorgon/Ladon/Khronos/Req-Ticket/STUB ------
#[test]
fn player_signing_matches_every_row() {
    let rows = load("player-signing.json");
    for row in rows.as_array().unwrap() {
        let query = row["query"].as_str().unwrap();
        let body: Option<Vec<u8>> = if row["body"].is_null() {
            None
        } else {
            Some(row["body"].as_str().unwrap().as_bytes().to_vec())
        };
        let device_id = row["deviceId"].as_str().unwrap();
        let now = row["now"].as_i64().unwrap();
        let nonce: [u8; 11] = hex_decode(row["nonce"].as_str().unwrap())
            .try_into()
            .unwrap();
        let headers = PlayerSignature.headers(query, body.as_deref(), device_id, now, &nonce);
        let got: std::collections::BTreeMap<String, String> = headers
            .iter()
            .map(|(k, v)| (k.to_lowercase(), v.clone()))
            .collect();
        let expected = row["headers"].as_object().unwrap();
        for (k, v) in expected {
            assert_eq!(v.as_str().unwrap(), got[&k.to_lowercase()], "player header {k}");
        }
        assert_eq!(expected.len(), got.len(), "player header count");
        assert!(!got.contains_key("x-medusa"), "player must not carry X-Medusa");
    }
}

// --- regression: empty-bytes vs null body ----------------------------------
#[test]
fn v5_get_empty_bytes_differs_from_null_body() {
    let vals: Vec<(String, String)> = vec![
        ("device_id".to_string(), "123".to_string()),
        ("iid".to_string(), "456".to_string()),
    ];
    let mk = || {
        V5Signer::new(
            Box::new(|| 1_800_000_000_000),
            vals.clone(),
            Box::new(|| 0.5),
            "synthetic".to_string(),
        )
    };
    let empty = mk().sign_video_tab_get("https://example.test/m", &vals, 1_800_000_000_000);
    let none = mk().sign_playback("https://example.test/m", &vals, None, 1_800_000_000_000);
    // Empty-bytes GET fallback omits x-ss-stub; MD5(empty) is the digest value.
    assert_eq!(None, empty.header("x-ss-stub"));
    assert_eq!("d41d8cd98f00b204e9800998ecf8427e", hex(&md5(b"")));
    assert_ne!(empty.header("x-medusa"), none.header("x-medusa"));
}

// --- regression: player signature binds body/query/device ------------------
#[test]
fn player_signature_binds_body_query_and_device() {
    let nonce = [0u8; 11];
    let base = PlayerSignature.headers("aid=8662&device_id=333", Some(b"{}"), "333", 1_800_500_000_123, &nonce);
    let get = |h: &[(String, String)], k: &str| h.iter().find(|(a, _)| a == k).unwrap().1.clone();
    let diff_body = PlayerSignature.headers("aid=8662&device_id=333", Some(b"{\"video_id\":\"2\"}"), "333", 1_800_500_000_123, &nonce);
    let diff_id = PlayerSignature.headers("aid=8662&device_id=333", Some(b"{}"), "444", 1_800_500_000_123, &nonce);
    let diff_q = PlayerSignature.headers("aid=8662&device_id=444", Some(b"{}"), "333", 1_800_500_000_123, &nonce);
    assert_ne!(get(&base, "X-Gorgon"), get(&diff_body, "X-Gorgon"));
    assert_ne!(get(&base, "X-Argus"), get(&diff_body, "X-Argus"));
    assert_ne!(get(&base, "X-Argus"), get(&diff_id, "X-Argus"));
    assert_ne!(get(&base, "X-Gorgon"), get(&diff_q, "X-Gorgon"));
}

// --- regression: comment signature matches Kotlin reference ----------------
#[test]
fn comment_signature_matches_kotlin_reference() {
    let nonce: [u8; 11] = core::array::from_fn(|i| i as u8);
    let h = CommentSignature.headers("aid=8662&device_id=123", 1_700_000_000_123, &nonce);
    let get = |k: &str| h.iter().find(|(a, _)| a == k).unwrap().1.clone();
    assert_eq!("840420e100007c44bd0bfe74163888622f1454edf858fca6234c", get("X-Gorgon"));
    assert_eq!("AgMEBVbVr6bCGXEl3RbL1aAkpFGUXoV+4yYWolKDMC0DpDXW", get("X-Ladon"));
    assert_eq!(
        "PMxPj+JImxTKEfQuAsVmWpqWW55ysbz50VgZsw7nAusOgw1l8frdM9uBXSga5sP42uqiFTi9IcF4fLQ1tKcCzvCOSimC41NEVEjNJLzfEjRxKwyqbtbQ2qLvZl/PhMRPjEMMqLnDX064CGeH7Rt9JbxGmLTNLw4v83XXXrMDozK17tDXIJ3nJPCCh70TOfOE//cWmfoxWrWZ68qMlErAsRCe",
        get("X-Argus")
    );
}
