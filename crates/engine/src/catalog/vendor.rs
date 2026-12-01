// SPDX-License-Identifier: GPL-3.0-only
//! Vendor catalog request construction: hosts, query parameters, signed headers.
//!
//! Ported from hongguoTV commit 101dc55: `RecommendationFeed.kt` (parameter map,
//! paging context, `FEED_HOSTS`, the unsigned-feed fallback) and
//! `ContentRepository.kt` (`signedRequest`, the per-endpoint hosts). GPL-3.0-only.
//!
//! Why this module exists: the upstream rejects a bare path with
//! `{"code":100103,"message":"PARAM_INVALID"}`. Every catalog request must carry
//! the vendor device parameter set, a `_rticket`, and — for everything except the
//! recommendation feed — the signed header set produced by
//! [`crate::crypto::Signer`]. Building those by hand at each call site is how the
//! feed ended up with `?page=1` and no parameters at all.

use std::collections::BTreeMap;

/// Recommendation hosts live on [`crate::catalog::FEED_HOSTS`] (the rotation the
/// [`crate::catalog::CatalogHosts`] helper walks).
///
/// Host serving `multi-detail/v1` (`ContentRepository.producerMetadata`).
pub const DETAIL_HOST: &str = "api5-normal-sinfonlinec.fqnovel.com";

/// App build the catalog requests advertise.
const VERSION_CODE: &str = "73532";
const VERSION_NAME: &str = "7.3.5.32";

/// The vendor device parameter set (`VendorConstants.device` overlay).
fn device_params() -> Vec<(String, String)> {
    [
        ("aid", "8662"),
        ("app_name", "novelread"),
        ("channel", "update_64"),
        ("device_platform", "android"),
        ("os", "android"),
        ("ssmix", "a"),
        ("device_type", "25053RT47C"),
        ("device_brand", "Redmi"),
        ("language", "zh"),
        ("os_api", "36"),
        ("os_version", "16"),
        ("resolution", "1280*2772"),
        ("dpi", "520"),
        ("ac", "wifi"),
    ]
    .into_iter()
    .map(|(key, value)| (key.to_string(), value.to_string()))
    .collect()
}

/// Base query every catalog request carries, plus the registered identity when
/// one is known. `_rticket` is appended last by the caller so a retry always
/// mints a fresh one (the Kotlin signer never re-uses a ticket).
pub fn catalog_params(device: &BTreeMap<String, String>, now_ms: i64) -> Vec<(String, String)> {
    let mut params = device_params();
    let mut push = |key: &str, value: &str| {
        if !value.is_empty() {
            params.push((key.to_string(), value.to_string()));
        }
    };
    push("version_code", VERSION_CODE);
    push("version_name", VERSION_NAME);
    push("manifest_version_code", VERSION_CODE);
    push("update_version_code", VERSION_CODE);
    push("device_id", device.get("device_id").map(String::as_str).unwrap_or(""));
    push(
        "iid",
        device
            .get("iid")
            .or_else(|| device.get("install_id"))
            .map(String::as_str)
            .unwrap_or(""),
    );
    push("cdid", device.get("cdid").map(String::as_str).unwrap_or(""));
    params.push(("_rticket".to_string(), now_ms.max(0).to_string()));
    params
}

/// Query for the first mall-tab screen (`RecommendationFeed.page`, tab branch).
///
/// `offset`/`client_req_type` are the vendor's paging pair: `offset` is the
/// number of cards already delivered and `client_req_type` is `1` for the first
/// screen and `2` for a continuation.
pub fn tab_params(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    offset: i64,
    session: &str,
) -> Vec<(String, String)> {
    let mut params = catalog_params(device, now_ms);
    params.push(("tab_type".into(), "16".into()));
    params.push(("bottom_tab_type".into(), "7".into()));
    params.push(("landing_bottom_tab_type".into(), "7".into()));
    params.push(("offset".into(), offset.max(0).to_string()));
    params.push((
        "client_req_type".into(),
        if offset <= 0 { "1" } else { "2" }.into(),
    ));
    if !session.is_empty() {
        params.push(("session_id".into(), session.to_string()));
    }
    params
}

/// Query for a `cell/change/v1` continuation (`RecommendationFeed.page`, flow branch).
pub fn cell_change_params(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    offset: i64,
    flow: &crate::catalog::home::CellFlow,
    seen_ids: &[String],
) -> Vec<(String, String)> {
    let mut params = catalog_params(device, now_ms);
    params.push(("cell_id".into(), flow.cell_id.clone()));
    params.push(("plan_id".into(), flow.plan_id.clone()));
    params.push(("version_tag".into(), flow.version_tag.clone()));
    params.push(("client_template".into(), "7".into()));
    params.push(("change_type".into(), "0".into()));
    params.push(("client_req_type".into(), "2".into()));
    params.push(("offset".into(), offset.max(0).to_string()));
    if !seen_ids.is_empty() {
        params.push(("filter_ids".into(), seen_ids.join(",")));
    }
    params
}

/// Render `values` as a `k=v&k=v` query string.
pub fn encode_query(values: &[(String, String)]) -> String {
    values
        .iter()
        .map(|(key, value)| {
            format!(
                "{}={}",
                urlencoding::encode(key),
                urlencoding::encode(value)
            )
        })
        .collect::<Vec<_>>()
        .join("&")
}

/// Append `values` to `base` as a query string.
pub fn with_query(base: &str, values: &[(String, String)]) -> String {
    let mut url = match reqwest::Url::parse(base) {
        Ok(url) => url,
        Err(_) => return base.to_string(),
    };
    {
        let mut pairs = url.query_pairs_mut();
        for (key, value) in values {
            pairs.append_pair(key, value);
        }
    }
    url.to_string()
}

/// The `User-Agent` the vendor serves catalog data to (`VendorConstants.VIDEO_UA`).
pub const VIDEO_UA: &str = "com.phoenix.read/71332 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3; Cronet/TTNetVersion:04657795 2026-01-23 QuicVersion:c67e9834 2025-09-08)";

/// Headers every catalog request must send (`ContentRepository.signedRequest`).
///
/// `extra` carries the signer output or a `Cookie`, whichever applies.
pub fn catalog_headers(extra: &[(String, String)]) -> Vec<(String, String)> {
    let mut headers = vec![
        ("User-Agent".to_string(), VIDEO_UA.to_string()),
        ("Accept-Language".to_string(), "zh-CN,zh;q=0.9".to_string()),
        ("Accept".to_string(), "application/json".to_string()),
    ];
    for (name, value) in extra {
        // A signed header replaces the default of the same name.
        if let Some(slot) = headers
            .iter_mut()
            .find(|(existing, _)| existing.eq_ignore_ascii_case(name))
        {
            slot.1 = value.clone();
        } else {
            headers.push((name.clone(), value.clone()));
        }
    }
    headers
}

/// A [`Signer`] wired the same way the playback resolver wires its own:
/// wall clock, the device map as the signing context, a random source and a
/// per-process nonce. Content endpoints reject an unsigned request with a blank
/// `200`, so detail/search/related all sign.
pub fn signer(device: &crate::crypto::DeviceMap) -> crate::crypto::Signer {
    crate::crypto::Signer::new(
        Box::new(now_ms),
        device.clone(),
        Box::new(|| {
            use rand::Rng;
            rand::thread_rng().gen::<f64>()
        }),
        process_nonce(),
        true,
    )
}

/// Sign a catalog GET: returns the final URL (query included) and the headers.
///
/// `base` must be the endpoint URL without a query string.
pub fn signed_get(
    signer: &crate::crypto::Signer,
    base: &str,
    values: &[(&str, String)],
    device: &crate::crypto::DeviceMap,
) -> (String, Vec<(String, String)>) {
    let mut query: crate::crypto::DeviceMap = values
        .iter()
        .map(|(key, value)| ((*key).to_string(), value.clone()))
        .collect();
    for (key, value) in catalog_params(&device.iter().cloned().collect(), now_ms()) {
        query.push((key, value));
    }
    let (url, headers, _) = signer.sign(base, &query, None, Some(device), false);
    (url, catalog_headers(&headers))
}

/// Milliseconds since the Unix epoch.
fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Per-process signing nonce shaped like the app's.
fn process_nonce() -> String {
    use base64::Engine;
    use rand::RngCore;
    let mut bytes = [0u8; 18];
    rand::thread_rng().fill_bytes(&mut bytes);
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tab_params_carry_the_vendor_device_set() {
        let device = BTreeMap::new();
        let params = tab_params(&device, 1_700_000_000_000, 0, "");
        let get = |key: &str| {
            params
                .iter()
                .find(|(k, _)| k == key)
                .map(|(_, v)| v.as_str())
        };
        assert_eq!(get("aid"), Some("8662"));
        assert_eq!(get("app_name"), Some("novelread"));
        assert_eq!(get("tab_type"), Some("16"));
        assert_eq!(get("offset"), Some("0"));
        assert_eq!(get("client_req_type"), Some("1"));
        assert_eq!(get("_rticket"), Some("1700000000000"));
        // No identity yet: those keys must be absent rather than empty.
        assert_eq!(get("device_id"), None);
        assert_eq!(get("session_id"), None);
    }

    #[test]
    fn tab_params_switch_to_continuation_and_carry_identity() {
        let mut device = BTreeMap::new();
        device.insert("device_id".to_string(), "1914665926949008".to_string());
        device.insert("iid".to_string(), "1914665927461008".to_string());
        let params = tab_params(&device, 1, 12, "sess-1");
        let get = |key: &str| {
            params
                .iter()
                .find(|(k, _)| k == key)
                .map(|(_, v)| v.as_str())
        };
        assert_eq!(get("offset"), Some("12"));
        assert_eq!(get("client_req_type"), Some("2"));
        assert_eq!(get("session_id"), Some("sess-1"));
        assert_eq!(get("device_id"), Some("1914665926949008"));
        assert_eq!(get("iid"), Some("1914665927461008"));
    }

    #[test]
    fn cell_change_params_carry_the_flow_context() {
        let flow = crate::catalog::home::CellFlow {
            cell_id: "7294257141911650341".into(),
            plan_id: "7294257258253254693".into(),
            version_tag: "v1".into(),
        };
        let params = cell_change_params(&BTreeMap::new(), 1, 6, &flow, &["1".into(), "2".into()]);
        let get = |key: &str| {
            params
                .iter()
                .find(|(k, _)| k == key)
                .map(|(_, v)| v.as_str())
        };
        assert_eq!(get("cell_id"), Some("7294257141911650341"));
        assert_eq!(get("plan_id"), Some("7294257258253254693"));
        assert_eq!(get("client_template"), Some("7"));
        assert_eq!(get("client_req_type"), Some("2"));
        assert_eq!(get("filter_ids"), Some("1,2"));
    }

    #[test]
    fn catalog_headers_let_a_signed_header_override_the_default() {
        let headers = catalog_headers(&[("User-Agent".to_string(), "signed".to_string())]);
        assert_eq!(
            headers
                .iter()
                .filter(|(k, _)| k == "User-Agent")
                .map(|(_, v)| v.as_str())
                .collect::<Vec<_>>(),
            vec!["signed"]
        );
        assert!(headers.iter().any(|(k, _)| k == "Accept-Language"));
    }

    #[test]
    fn with_query_encodes_and_keeps_a_bare_host() {
        let url = with_query(
            "https://api5-normal-sinfonlinea.fqnovel.com/reading/bookapi/bookmall/tab/v1/",
            &[("aid".into(), "8662".into()), ("session_id".into(), "a b".into())],
        );
        assert!(url.starts_with("https://api5-normal-sinfonlinea.fqnovel.com/"));
        assert!(url.contains("aid=8662"));
        assert!(url.contains("session_id=a+b") || url.contains("session_id=a%20b"));
    }
}
