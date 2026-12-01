// SPDX-License-Identifier: GPL-3.0-only
// Task 5 verification: model parsing + codec selection (offline, inline JSON).
//
// Port of PlaybackModelsTest.kt / PlaybackCodecNegotiationTest.kt assertions
// (hongguoTV commit 101dc55). GPL-3.0-only.

use redfruit_engine::crypto::b64_encode;
use redfruit_engine::playback::parse::{
    candidates, candidates_for, fallback, model, renditions, tab_model, StreamInfo,
};
use redfruit_engine::playback::{is_playable, pick, select, DeviceCodecProfile, Rendition};
use serde_json::{json, Value};

fn row(height: i64, codec: &str, url: &str) -> Value {
    json!({ "vheight": height, "codec_type": codec, "main_url": url })
}

fn sized(height: i64) -> Value {
    row(height, "h264", "https://example.com/video")
}

fn wire_model(rows: Vec<Value>) -> Value {
    json!({ "video_list": rows, "key_seed": "" })
}

fn object_model(rows: Vec<(&str, Value)>) -> Value {
    let mut map = serde_json::Map::new();
    for (name, value) in rows {
        map.insert(name.to_string(), value);
    }
    json!({ "video_list": map })
}

fn profile(supports_hevc: bool, max_height: u32) -> DeviceCodecProfile {
    DeviceCodecProfile {
        supports_hevc,
        max_height,
    }
}

// --------------------------------------------------------------- 1. quality caps

#[test]
fn array_and_object_lists_keep_quality_limits() {
    // Array-shaped `video_list`.
    let rows = candidates(&wire_model(vec![sized(1080), sized(480)]));
    assert_eq!("480P", pick(&rows, 720).unwrap().quality);

    // Object-shaped `video_list` (named gears).
    let object = object_model(vec![("hd", sized(720)), ("fhd", sized(1080))]);
    assert_eq!("720P", pick(&candidates(&object), 720).unwrap().quality);

    // The rendition-level selection agrees with `pick`.
    let rows = renditions(&object);
    let chosen = select(&rows, &profile(true, 1080), 720).unwrap();
    assert_eq!(720, chosen.quality);
}

// ------------------------------------------------- 2. per-candidate isolation

#[test]
fn bad_codec_key_and_url_are_isolated_per_candidate() {
    // A broken spade key, a bytevc2 row nested in `video_meta`, a bytevc2 row by
    // name and a non-http URL must each drop only themselves.
    let mut invalid_key = sized(1080);
    invalid_key["spade_a"] = json!("broken");
    let mut nested_codec = sized(1080);
    nested_codec["video_meta"] = json!({ "codec_type": "bvc2" });

    let rows = candidates(&wire_model(vec![
        row(1080, "ByteVC2", "https://example.com/video"),
        nested_codec,
        invalid_key,
        sized(1080),
        sized(480),
    ]));
    // Two survive: the valid 1080 row and the 480 fallback.
    assert_eq!(2, rows.len());
    assert_eq!("1080P", pick(&rows, 1080).unwrap().quality);

    // Isolation is per candidate, so the 480-only model still plays.
    let only_valid = candidates(&wire_model(vec![row(1080, "bytevc2", "https://example.com/a"), sized(480)]));
    assert_eq!(1, only_valid.len());
    assert_eq!("480P", pick(&only_valid, 1080).unwrap().quality);
}

// ------------------------------------------------------- 3. URL credential ban

#[test]
fn rejects_credentials_in_url() {
    assert!(renditions(&wire_model(vec![row(
        720,
        "h264",
        "https://user:password@example.com/video"
    )]))
    .is_empty());
    assert!(renditions(&wire_model(vec![row(720, "h264", "file:///tmp/a.mp4")])).is_empty());
    assert!(!is_playable("https://u:p@ok.test/a.mp4"));
    assert!(!is_playable("ftp://ok.test/a.mp4"));
    assert!(is_playable("https://ok.test/a.mp4"));
}

// ------------------------------------------------------ 4. backup URL promotion

#[test]
fn bad_primary_uses_valid_backup() {
    let mut only_backup = row(1080, "h264", "https://user:password@example.com/video");
    only_backup["backup_url_1"] = json!("https://example.com/backup");
    let rows = candidates(&wire_model(vec![only_backup]));
    assert_eq!(1, rows.len());
    assert_eq!("https://example.com/backup", rows[0].url);
    // The promoted backup is no longer a separate alternate.
    assert!(rows[0].backup_url.is_none());

    // A distinct backup is preserved for CDN failover.
    let main = "https://example.com/video";
    let alternate = "https://backup.example.com/video";
    let mut both = row(720, "h264", main);
    both["backup_url_1"] = json!(alternate);
    let parsed = renditions(&wire_model(vec![both])).remove(0);
    assert_eq!(main, parsed.url);
    assert_eq!(Some(alternate.to_string()), parsed.backup_url);

    // The same URL twice is not an alternate.
    let mut same = row(720, "h264", main);
    same["backup_url_1"] = json!(main);
    assert!(renditions(&wire_model(vec![same])).remove(0).backup_url.is_none());
}

// ------------------------------------------------------ 5. base64 / escaping

#[test]
fn plain_base64_and_escaped_url_accepted() {
    let encoded = b64_encode(b"https://example.com/base64");
    let rows = candidates(&wire_model(vec![row(720, "h264", &encoded)]));
    assert_eq!("https://example.com/base64", rows[0].url);

    // A JSON-escaped (wire) URL decodes to the plain URL.
    let escaped: Value =
        serde_json::from_str(r#"{"video_list":[{"vheight":720,"codec_type":"h264","main_url":"https:\/\/example.com\/video"}]}"#)
            .expect("escaped fixture");
    let parsed = renditions(&escaped).remove(0);
    assert_eq!("https://example.com/video", parsed.url);
}

// --------------------------------------------- 6. portrait / unknown qualities

#[test]
fn portrait_dimensions_keep_quality() {
    let mut described = row(0, "h264", "https://example.com/video");
    described["quality_desc"] = json!("720P");
    let mut portrait = row(1920, "h264", "https://example.com/portrait");
    portrait["vwidth"] = json!(1080);

    assert_eq!(
        "720P",
        pick(&candidates(&wire_model(vec![described, portrait.clone()])), 720)
            .unwrap()
            .quality
    );
    assert_eq!(
        "1080P",
        pick(&candidates(&wire_model(vec![portrait])), 1080).unwrap().quality
    );

    // An unknown quality never displaces a known one, and stands alone as 自动.
    assert_eq!(
        "480P",
        pick(&candidates(&wire_model(vec![row(0, "h264", "https://a.test/x"), sized(480)])), 720)
            .unwrap()
            .quality
    );
    assert_eq!(
        "自动",
        pick(&candidates(&wire_model(vec![row(0, "h264", "https://a.test/x")])), 720)
            .unwrap()
            .quality
    );
}

// ------------------------------------------------- 7. strict episode matching

#[test]
fn wrong_episode_is_never_silently_selected() {
    // Batch layout: another episode's rows must never be substituted.
    let batch = json!({ "456": { "video_model": wire_model(vec![sized(720)]) } });
    assert!(model(&batch, "123").is_none());

    // The requested episode resolves, whether the model is an object or a JSON
    // string.
    let mut batch = batch;
    batch["123"] = json!({ "video_model": wire_model(vec![sized(720)]) });
    assert!(model(&batch, "123").is_some());
    batch["123"] = json!({ "video_model": wire_model(vec![sized(720)]).to_string() });
    assert!(model(&batch, "123").is_some());

    // The `1004` batch wrapper is honoured too.
    let wrapped = json!({ "1004": { "123": { "video_model": wire_model(vec![sized(720)]) } } });
    assert!(model(&wrapped, "123").is_some());
    assert!(model(&wrapped, "999").is_none());

    // `video_tab` layout: only the requested id, never the first row.
    let tab = json!({ "video_model_data": { "456": { "video_model": wire_model(vec![sized(720)]) } } });
    assert!(tab_model(&tab, "123").is_none());
    let tab = json!({ "video_model_data": { "123": { "video_model": wire_model(vec![sized(720)]) } } });
    assert!(tab_model(&tab, "123").is_some());
}

// --------------------------------------------------------- 8. fallback shapes

#[test]
fn fallback_strips_audio_encrypt_and_rejects_unsafe_schemes() {
    for raw in [
        json!("https://example.com/f"),
        json!({ "fallback_api": "https://example.com/f" }),
        json!(["https://example.com/f"]),
    ] {
        let model = json!({ "fallback_api": raw });
        assert_eq!("https://example.com/f", fallback(&model).unwrap());
    }

    // The TV never asks the fallback for the audio-encrypt stream.
    let model = json!({
        "fallback_api": "https://vas.example.org/video/fplay?codec_type=4&stream_type=audio_encrypt&quality=hd"
    });
    let negotiated = fallback(&model).expect("https fallback");
    assert!(!negotiated.contains("audio_encrypt"), "{negotiated}");
    assert!(negotiated.contains("codec_type=4"), "{negotiated}");
    assert!(negotiated.contains("quality=hd"), "{negotiated}");

    // Unsafe schemes and credentials are refused.
    assert!(fallback(&json!({ "fallback_api": "http://example.com/f" })).is_none());
    assert!(fallback(&json!({ "fallback_api": "file:///etc/passwd" })).is_none());
    assert!(fallback(&json!({ "fallback_api": "https://u:p@example.com/f" })).is_none());
    assert!(fallback(&json!({ "fallback_api": 7 })).is_none());
}

// ------------------------------------------------- 9. hardware codec choice

#[test]
fn hevc_unsupported_device_prefers_h264() {
    let rows = vec![
        Rendition {
            url: "https://cdn.test/hevc-1080.mp4".into(),
            backup_url: None,
            key_b64: None,
            quality: 1080,
            codec: "hevc".into(),
            width: 1080,
            height: 1920,
            bitrate: 2_400_000,
            label: "1080P".into(),
        },
        Rendition {
            url: "https://cdn.test/avc-720.mp4".into(),
            backup_url: None,
            key_b64: None,
            quality: 720,
            codec: "h264".into(),
            width: 720,
            height: 1280,
            bitrate: 1_200_000,
            label: "720P".into(),
        },
    ];

    let h264_only = select(&rows, &profile(false, 1080), 1080).expect("h264 rendition");
    assert_eq!("https://cdn.test/avc-720.mp4", h264_only.url);

    // A device that decodes HEVC keeps the higher tier.
    let hevc_capable = select(&rows, &profile(true, 1080), 1080).expect("hevc rendition");
    assert_eq!("https://cdn.test/hevc-1080.mp4", hevc_capable.url);

    // With no H.264 row at all the HEVC tier stays as a marked fallback.
    let hevc_only = vec![rows[0].clone()];
    let fallback = select(&hevc_only, &profile(false, 1080), 1080).expect("compatibility row");
    assert_eq!("hevc", fallback.codec);

    // The panel height caps the choice even when the quality cap allows more.
    let capped = select(&rows, &profile(true, 720), 2160).expect("capped rendition");
    assert_eq!(720, capped.quality);
}

#[test]
fn candidates_for_drops_hevc_when_player_cannot_decode_it() {
    let m = wire_model(vec![
        row(1080, "h265", "https://ok.test/hevc.mp4"),
        row(720, "h264", "https://ok.test/avc.mp4"),
    ]);

    let all = candidates_for(&m, true);
    assert_eq!(2, all.len());

    let avc_only = candidates_for(&m, false);
    assert_eq!(1, avc_only.len());
    assert_eq!("https://ok.test/avc.mp4", avc_only[0].url);
}

#[test]
fn empty_model_yields_no_playable_source() {
    let m = wire_model(vec![]);
    assert!(renditions(&m).is_empty());
    let infos: Vec<StreamInfo> = candidates(&m);
    assert!(pick(&infos, 1080).is_err());
    assert!(select(&renditions(&m), &profile(true, 1080), 1080).is_none());
    assert!(model(&json!({}), "123").is_none());
}

#[test]
fn encrypted_variant_without_a_key_is_never_treated_as_clear() {
    let mut encrypted = row(720, "h264", "https://example.com/video");
    encrypted["encrypt_info"] = json!({ "encrypt": true });
    assert!(candidates(&wire_model(vec![encrypted])).is_empty());

    // `encrypt: false` is an explicit clear stream and keeps its metadata.
    let mut clear = row(0, "h264", "https://example.com/video");
    clear["video_meta"] = json!({ "vwidth": 720, "vheight": 1280, "definition": "720p" });
    clear["encrypt_info"] = json!({ "encrypt": false });
    let parsed = renditions(&wire_model(vec![clear])).remove(0);
    assert_eq!(720, parsed.quality);
    assert_eq!(720, parsed.width);
    assert_eq!(1280, parsed.height);
    assert!(parsed.key().is_none());
}
