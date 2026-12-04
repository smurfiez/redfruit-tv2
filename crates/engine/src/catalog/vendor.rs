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

use crate::catalog::home::{valid_filter_option_id, DISCOVER_FILTER_LABELS};
use std::collections::BTreeMap;

/// Recommendation hosts live on [`crate::catalog::FEED_HOSTS`] (the rotation the
/// [`crate::catalog::CatalogHosts`] helper walks).
///
/// Host serving `multi-detail/v1` (`ContentRepository.producerMetadata`).
pub const DETAIL_HOST: &str = "api5-normal-sinfonlinec.fqnovel.com";

/// App build the catalog requests advertise.
const VERSION_CODE: &str = "73532";
const VERSION_NAME: &str = "7.3.5.32";

/// Version fingerprint for one signed request family.
#[derive(Clone, Copy)]
pub struct CatalogVersion {
    pub code: &'static str,
    pub name: &'static str,
}

/// CloudAccount's signed GET overlay.
pub const CLOUD_GET_VERSION: CatalogVersion = CatalogVersion {
    code: "72232",
    name: "7.2.2.32",
};

/// CloudAccount's signed POST overlay.
pub const CLOUD_POST_VERSION: CatalogVersion = CatalogVersion {
    code: "73932",
    name: "7.3.9.32",
};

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
    catalog_params_with_version(
        device,
        now_ms,
        CatalogVersion {
            code: VERSION_CODE,
            name: VERSION_NAME,
        },
    )
}

/// [`catalog_params`] with the method-specific app version overlay used by the
/// cloud account endpoints.
pub fn catalog_params_with_version(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    version: CatalogVersion,
) -> Vec<(String, String)> {
    let mut params = device_params();
    let mut push = |key: &str, value: &str| {
        if !value.is_empty() {
            params.push((key.to_string(), value.to_string()));
        }
    };
    push("version_code", version.code);
    push("version_name", version.name);
    push("manifest_version_code", version.code);
    push("update_version_code", version.code);
    push(
        "device_id",
        device.get("device_id").map(String::as_str).unwrap_or(""),
    );
    push(
        "iid",
        device
            .get("iid")
            .or_else(|| device.get("install_id"))
            .map(String::as_str)
            .unwrap_or(""),
    );
    push("cdid", device.get("cdid").map(String::as_str).unwrap_or(""));
    // Fingerprint fields search/suggest validate but the feed ignores. Values
    // mirror the live anonymous client; `host_abi` follows the identity when the
    // device map knows it.
    push(
        "openudid",
        device.get("openudid").map(String::as_str).unwrap_or(""),
    );
    push(
        "host_abi",
        device
            .get("host_abi")
            .map(String::as_str)
            .unwrap_or("armeabi-v7a"),
    );
    params.push(("dragon_device_type".into(), "phone".into()));
    params.push(("pv_player".into(), version.code.into()));
    params.push(("compliance_status".into(), "0".into()));
    params.push(("need_personal_recommend".into(), "1".into()));
    params.push(("player_so_load".into(), "1".into()));
    params.push(("is_android_pad_screen".into(), "0".into()));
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

/// Query for the search tab page (`SignedSearchPairsFor`).
///
/// Search is the one content endpoint that validates the registered identity, so
/// `device` must carry `device_id` / `iid` / `cdid` — see
/// [`crate::identity::register`]. `tab` is the vendor tab (`11` = short drama).
pub fn search_params(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    query: &str,
    count: i64,
    offset: i64,
    tab: &str,
) -> Vec<(String, String)> {
    search_params_with_cursor(device, now_ms, query, count, offset, tab, "", "")
}

/// [`search_params`] with the continuation state page 2+ needs.
///
/// `search_id` and `passback` are the opaque tokens the previous tab page
/// returned; appending them lets upstream continue the same search session
/// instead of re-running the query from scratch. Blank tokens are omitted, so
/// page 1 produces the exact legacy parameter set.
#[allow(clippy::too_many_arguments)] // the plan's verbatim signature; not worth a struct yet
pub fn search_params_with_cursor(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    query: &str,
    count: i64,
    offset: i64,
    tab: &str,
    search_id: &str,
    passback: &str,
) -> Vec<(String, String)> {
    let mut params = catalog_params(device, now_ms);
    params.push(("query".into(), query.to_string()));
    params.push(("tab_type".into(), tab.to_string()));
    params.push(("count".into(), count.max(1).to_string()));
    params.push(("offset".into(), offset.max(0).to_string()));
    params.push(("use_correct".into(), "true".into()));
    params.push(("bookshelf_search_plan".into(), "4".into()));
    params.push(("search_source".into(), SEARCH_SOURCE_HOME.into()));
    params.push(("tab_name".into(), "feed".into()));
    params.push(("bookstore_tab".into(), "16".into()));
    params.push(("user_is_login".into(), "0".into()));
    if !search_id.is_empty() {
        params.push(("search_id".into(), search_id.to_string()));
    }
    if !passback.is_empty() {
        params.push(("passback".into(), passback.to_string()));
    }
    params
}

/// Query for search suggestions (`SignedSuggestPairs`): `q`, not `query`.
pub fn suggest_params(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    prefix: &str,
    count: i64,
) -> Vec<(String, String)> {
    let mut params = catalog_params(device, now_ms);
    params.push(("q".into(), prefix.to_string()));
    params.push(("count".into(), count.max(1).to_string()));
    params.push(("search_source".into(), SEARCH_SOURCE_HOME.into()));
    params.push(("user_is_login".into(), "0".into()));
    params
}

/// Query for the detail page's related-video feed (`SignedPlanPairsFrom`).
///
/// The plan endpoint is the generic feed the related-video rail reuses; `from`
/// is the scene discriminator (`select_panel_recommend`) and `session_uuid` is a
/// fresh random UUID minted per call, exactly as the shipped client sends it.
pub fn plan_params(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    from: &str,
    book_id: &str,
    session_uuid: &str,
) -> Vec<(String, String)> {
    let mut params = catalog_params(device, now_ms);
    params.push(("book_id".into(), book_id.to_string()));
    params.push(("from".into(), from.to_string()));
    params.push(("scene".into(), "10".into()));
    params.push(("session_uuid".into(), session_uuid.to_string()));
    params.push(("user_is_login".into(), "0".into()));
    params
}

/// Query for a creator / producer profile page (`SignedProfilePairs`).
///
/// `user_id` is the profile owner (a studio's media/user id) and the call is
/// signed with the guest device identity.
pub fn profile_params(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    user_id: &str,
) -> Vec<(String, String)> {
    let mut params = catalog_params(device, now_ms);
    params.push(("user_id".into(), user_id.to_string()));
    params.push(("user_is_login".into(), "0".into()));
    params
}

/// A fresh random v4 UUID for the plan feed's `session_uuid` field.
pub fn random_session_uuid() -> String {
    use rand::RngCore;
    let mut raw = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut raw);
    raw[6] = (raw[6] & 0x0f) | 0x40; // version 4
    raw[8] = (raw[8] & 0x3f) | 0x80; // RFC 4122 variant
    let hex = crate::crypto::hex_encode(&raw);
    format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32]
    )
}

/// Creator profile path (`PathProfile` — `GET /reading/user/profile/get/v1/`).
pub const PROFILE_PATH: &str = "/reading/user/profile/get/v1/";

/// Category-front path: the tab list the discover screen reads
/// (`ParseCategoryFront` — `data.category_tab_config`).
pub const CATEGORY_FRONT_PATH: &str = "/reading/bookapi/new_category/front/v1/";

/// Discover landpage path: the short-drama filter feed
/// (`ParseShortFilter` — `data.video_data`, `data.selector_rows`).
pub const DISCOVER_LANDPAGE_PATH: &str = "/reading/distribution/category/landpage/v1/";

/// Build the per-user works path. The tabs list and the works items share it;
/// the POST body selects which one the server answers.
pub fn user_works_path(user_id: &str) -> String {
    format!("/novel/commentapi/user/profile/{user_id}/v1")
}

/// `UserWorksTabsBody`: list a creator's work tabs (剧作 / 喜欢 / 收藏 …).
///
/// Live-verified against `星际动漫` — the response's `data.tabs[]` names the
/// 剧作 tab (`tab_type` 11) with `total` works.
pub fn user_works_tabs_body(user_id: &str) -> String {
    serde_json::json!({
        "aid": 8662,
        "comment_source": 1506,
        "extra_param": { "enter_source": "12" },
        "locate_album_id": "",
        "sort": "time_desc",
        "target_user_id": user_id
    })
    .to_string()
}

/// `UserWorksBody`: one page of a creator's works under `tab_type` / `sub_tab_type`.
///
/// `cursor` is the opaque pagination string from the previous page's
/// `common_list_info.cursor`; pass `""` for the first page. Live-verified with
/// `tab_type = 11, sub_tab_type = 0` → `data.data_list[].video{…}`.
pub fn user_works_body(user_id: &str, cursor: &str, tab_type: i64, sub_tab_type: i64) -> String {
    serde_json::json!({
        "comment_source": 1506,
        "count": 18,
        "cursor": cursor,
        "extra_param": { "is_video_tab_comment": "1" },
        "locate_post_id": "",
        "profile_user_type": 0,
        "sort": "time_desc",
        "sub_tab_type": sub_tab_type,
        "tab_type": tab_type,
        "target_user_id": user_id
    })
    .to_string()
}

/// `ShortFilterBody`: the discover landpage feed.
///
/// `offset` / `limit` / `session_id` must live at the top level of the JSON
/// payload for `/reading/distribution/category/landpage/v1/` to paginate beyond
/// the default first 15 items; `panel` and `content` are kept for compatibility.
pub fn short_filter_body(offset: i64, limit: i64, session_id: &str) -> String {
    short_filter_body_for(offset, limit, session_id, None)
}

/// [`short_filter_body`] with the optional discover gender `category_tab`.
///
/// `category_id` is the landpage gender filter id the server publishes in its
/// selector (`8` 全部 / `1` 男生 / `0` 女生); it is threaded into the `content`
/// request as `category_tab` so a category-selected discover page can page
/// server-side instead of filtering 18 cards client-side. `None` or an empty
/// string reproduces the legacy unfiltered payload byte for byte.
pub fn short_filter_body_for(
    offset: i64,
    limit: i64,
    session_id: &str,
    category_id: Option<&str>,
) -> String {
    let mut content = serde_json::json!({
        "req_scene": "",
        "offset": offset,
        "limit": limit,
        "need_selector_panel": false,
        "select_items": {},
        "session_id": session_id,
        "req_type": "only_content"
    });
    if let Some(category) = category_id.filter(|category| !category.is_empty()) {
        content["category_tab"] = serde_json::Value::String(category.to_string());
    }
    serde_json::json!({
        "offset": offset,
        "limit": limit,
        "session_id": session_id,
        "panel": { "req_scene": "", "need_selector_panel": false, "req_type": "only_panel" },
        "content": content
    })
    .to_string()
}

/// `/reading/distribution/category/landpage/v1/` body for a selector-filtered
/// discover page (ported from `DiscoveryFilters.kt`).
///
/// On the first page (`offset <= 0` with no session) the server must return the
/// selector panel (`need_selector_panel`, `req_type: default`); continuations
/// ask for content only and echo back the cursor's offset and session. Every
/// dimension is present in `select_items`, empty when unselected, so switching
/// one filter clears the others server-side. Unknown keys and malformed values
/// are dropped instead of being reflected into the request.
pub fn discover_filter_body(
    selections: &[(String, String)],
    offset: i64,
    limit: i64,
    session_id: &str,
) -> String {
    let is_first_page = offset <= 0 && session_id.is_empty();
    let mut select_items = serde_json::Map::new();
    for (key, _) in DISCOVER_FILTER_LABELS {
        select_items.insert((*key).to_string(), serde_json::json!([]));
    }
    let mut req_scene = "default";
    for (key, value) in selections {
        if !valid_filter_option_id(value)
            || !DISCOVER_FILTER_LABELS
                .iter()
                .any(|(known, _)| *known == key)
        {
            continue;
        }
        if key == "genre" && (value == "comic_series" || value == "ai_series") {
            req_scene = value;
        }
        select_items.insert(key.clone(), serde_json::json!([value]));
    }
    serde_json::json!({
        "offset": offset,
        "limit": limit,
        "need_selector_panel": is_first_page,
        "select_items": select_items,
        "session_id": session_id,
        "req_type": if is_first_page { "default" } else { "only_content" },
        "client_req_type": 3,
        "filter_ids": "",
        "req_scene": req_scene,
    })
    .to_string()
}

/// Search entered from the home page (first result screen).
const SEARCH_SOURCE_HOME: &str = "1";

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

/// The bookmall cell behind the short-drama ranking page.
pub const SHORT_RANK_CELL: &str = "7470092475068071998";

/// Query for one short-drama ranking page (`SignedShortRankPairs`).
///
/// `content` is a `RankContent` id the server publishes (`all` is its default);
/// `board` is one of that content's boards, empty for the server default.
pub fn short_rank_params(
    device: &BTreeMap<String, String>,
    now_ms: i64,
    content: &str,
    board: &str,
    offset: i64,
    seen: &[String],
    session: &str,
) -> Vec<(String, String)> {
    let mut params = catalog_params(device, now_ms);
    params.push(("cell_id".into(), SHORT_RANK_CELL.into()));
    params.push(("tab_type".into(), "26".into()));
    params.push((
        "selected_items".into(),
        if content.is_empty() {
            "all".into()
        } else {
            content.to_string()
        },
    ));
    if !board.is_empty() {
        params.push(("sub_selected_items".into(), board.to_string()));
    }
    params.push(("offset".into(), offset.max(0).to_string()));
    params.push(("limit".into(), "0".into()));
    params.push(("client_req_type".into(), "2".into()));
    params.push(("client_template".into(), "2".into()));
    params.push((
        "unlimited_selector_change_type".into(),
        if offset > 0 { "2".into() } else { "1".into() },
    ));
    if !seen.is_empty() && content != "ranklist_celebrity" {
        params.push(("filter_ids".into(), seen.join(",")));
    }
    if !session.is_empty() {
        params.push(("session_id".into(), session.to_string()));
    }
    params.push(("user_is_login".into(), "0".into()));
    params
}

/// Sign a catalog POST (the player's `video_detail` read).
pub fn signed_post(
    signer: &crate::crypto::Signer,
    base: &str,
    pairs: &[(String, String)],
    body: &str,
    device: &crate::crypto::DeviceMap,
) -> (String, Vec<(String, String)>) {
    signed_post_bytes(signer, base, pairs, body.as_bytes(), device)
}

/// Sign a catalog POST whose wire body is already encoded (for example gzip).
pub fn signed_post_bytes(
    signer: &crate::crypto::Signer,
    base: &str,
    pairs: &[(String, String)],
    body: &[u8],
    device: &crate::crypto::DeviceMap,
) -> (String, Vec<(String, String)>) {
    let query: crate::crypto::DeviceMap = pairs
        .iter()
        .filter(|(key, _)| key != "_rticket")
        .cloned()
        .collect();
    let (url, headers, _) = signer.sign(base, &query, Some(body), Some(device), false);
    (url, catalog_headers(&headers))
}

/// The JSON body of a `video_detail` read (`SeriesBody`).
pub fn series_body(series_id: &str) -> String {
    serde_json::json!({
        "series_id": series_id,
        "biz_param": {
            "caller_scene": "single_col",
            "detail_page_version": 0,
            "from_video_id": "",
            "need_all_video_definition": false,
            "need_mp4_align": false,
            "source": 4,
            "video_id_type": 1,
        }
    })
    .to_string()
}

/// Sign a catalog GET from an already-complete parameter list.
///
/// `_rticket` is dropped: the signer mints its own ticket together with `ts`, and
/// sending two of them fails validation.
pub fn signed_get_pairs(
    signer: &crate::crypto::Signer,
    base: &str,
    pairs: &[(String, String)],
    device: &crate::crypto::DeviceMap,
) -> (String, Vec<(String, String)>) {
    let query: crate::crypto::DeviceMap = pairs
        .iter()
        .filter(|(key, _)| key != "_rticket")
        .cloned()
        .collect();
    let (url, headers, _) = signer.sign(base, &query, None, Some(device), false);
    (url, catalog_headers(&headers))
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
    let mut pairs: Vec<(String, String)> = values
        .iter()
        .map(|(key, value)| ((*key).to_string(), value.clone()))
        .collect();
    pairs.extend(catalog_params(
        &device.iter().map(|(k, v)| (k.clone(), v.clone())).collect(),
        now_ms(),
    ));
    signed_get_pairs(signer, base, &pairs, device)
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
    fn cloud_versions_override_every_version_parameter() {
        for (version, code, name) in [
            (CLOUD_GET_VERSION, "72232", "7.2.2.32"),
            (CLOUD_POST_VERSION, "73932", "7.3.9.32"),
        ] {
            let params = catalog_params_with_version(&BTreeMap::new(), 1_700_000_000_000, version);
            let get = |key: &str| {
                params
                    .iter()
                    .find(|(candidate, _)| candidate == key)
                    .map(|(_, value)| value.as_str())
            };
            assert_eq!(get("version_code"), Some(code));
            assert_eq!(get("manifest_version_code"), Some(code));
            assert_eq!(get("update_version_code"), Some(code));
            assert_eq!(get("pv_player"), Some(code));
            assert_eq!(get("version_name"), Some(name));
        }
    }

    #[test]
    fn search_params_carry_the_identity_and_fingerprint() {
        let mut device = BTreeMap::new();
        device.insert("device_id".into(), "1914665926949008".into());
        device.insert("iid".into(), "1914665927461008".into());
        device.insert("cdid".into(), "d16cc944".into());
        device.insert("openudid".into(), "f1dca6ac9df3a159".into());
        let params = search_params(&device, 1, "完美", 20, 20, "11");
        let get = |key: &str| {
            params
                .iter()
                .find(|(k, _)| k == key)
                .map(|(_, v)| v.as_str())
        };
        // Without these the endpoint answers 100103 PARAM_INVALID.
        assert_eq!(get("device_id"), Some("1914665926949008"));
        assert_eq!(get("iid"), Some("1914665927461008"));
        assert_eq!(get("cdid"), Some("d16cc944"));
        assert_eq!(get("openudid"), Some("f1dca6ac9df3a159"));
        assert_eq!(get("host_abi"), Some("armeabi-v7a"));
        assert_eq!(get("compliance_status"), Some("0"));
        assert_eq!(get("query"), Some("完美"));
        assert_eq!(get("tab_type"), Some("11"));
        assert_eq!(get("offset"), Some("20"));
        assert_eq!(get("use_correct"), Some("true"));
        assert_eq!(get("bookshelf_search_plan"), Some("4"));
        assert_eq!(get("search_source"), Some("1"));
        assert_eq!(get("tab_name"), Some("feed"));
        assert_eq!(get("bookstore_tab"), Some("16"));
        assert_eq!(get("user_is_login"), Some("0"));
    }

    #[test]
    fn suggest_params_use_q_not_query() {
        let params = suggest_params(&BTreeMap::new(), 1, "完", 10);
        let keys: Vec<&str> = params.iter().map(|(k, _)| k.as_str()).collect();
        assert!(keys.contains(&"q"));
        assert!(!keys.contains(&"query"));
    }

    #[test]
    fn short_rank_params_switch_change_type_after_the_first_page() {
        let first = short_rank_params(&BTreeMap::new(), 1, "all", "", 0, &[], "");
        let get = |params: &[(String, String)], key: &str| {
            params
                .iter()
                .find(|(k, _)| k == key)
                .map(|(_, v)| v.as_str().to_string())
        };
        assert_eq!(
            get(&first, "unlimited_selector_change_type"),
            Some("1".to_string())
        );
        assert_eq!(get(&first, "cell_id"), Some(SHORT_RANK_CELL.to_string()));
        assert_eq!(get(&first, "selected_items"), Some("all".to_string()));
        let later = short_rank_params(&BTreeMap::new(), 1, "all", "", 20, &[], "");
        assert_eq!(
            get(&later, "unlimited_selector_change_type"),
            Some("2".to_string())
        );
    }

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
            &[
                ("aid".into(), "8662".into()),
                ("session_id".into(), "a b".into()),
            ],
        );
        assert!(url.starts_with("https://api5-normal-sinfonlinea.fqnovel.com/"));
        assert!(url.contains("aid=8662"));
        assert!(url.contains("session_id=a+b") || url.contains("session_id=a%20b"));
    }

    #[test]
    fn short_filter_body_carries_top_level_offset_limit_and_session_id() {
        let raw = short_filter_body(18, 18, "sess-1");
        let parsed: serde_json::Value = serde_json::from_str(&raw).expect("valid json");
        assert_eq!(parsed["offset"], 18);
        assert_eq!(parsed["limit"], 18);
        assert_eq!(parsed["session_id"], "sess-1");
        assert_eq!(parsed["content"]["offset"], 18);
        assert_eq!(parsed["content"]["limit"], 18);
        assert_eq!(parsed["content"]["session_id"], "sess-1");
    }
}
