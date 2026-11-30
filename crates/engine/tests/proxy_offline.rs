// SPDX-License-Identifier: GPL-3.0-only
// Task 6 verification: stream decrypt window + image proxy (wiremock, offline).

use redfruit_engine::crypto::media_crypto::{aes_ctr_for_test, Prepared, Sample};
use redfruit_engine::local_srv::image_proxy::fetch_image;
use redfruit_engine::local_srv::stream_proxy::decrypt_window;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

#[test]
fn stream_proxy_decrypts_window() {
    let key = [0x55u8; 16];
    let iv = [0x66u8; 16];
    let plaintext: Vec<u8> = (0..128u8).collect();
    let mut full = plaintext.clone();
    aes_ctr_for_test(&key, &iv, &mut full);
    let prepared = Prepared {
        header: Vec::new(),
        samples: vec![Sample { start: 0, end: 128, iv, encrypted_offset: 0 }],
    };
    let out = decrypt_window(&full, 16, 48, Some(&key), &prepared).unwrap();
    assert_eq!(&plaintext[16..48], &out[..]);
}

#[tokio::test]
async fn image_proxy_allows_image_and_rejects_html() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/ok.png"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(vec![1u8, 2, 3]).insert_header("content-type", "image/png"))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/bad"))
        .respond_with(ResponseTemplate::new(200).set_body_string("<html>").insert_header("content-type", "text/html"))
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let img = fetch_image(&client, &format!("{}/ok.png", server.uri()), "https://ref.test").await.unwrap();
    assert_eq!(vec![1, 2, 3], img.bytes);
    assert_eq!("image/png", img.content_type);

    let e = fetch_image(&client, &format!("{}/bad", server.uri()), "").await;
    assert!(e.is_err());
}

#[tokio::test]
async fn image_proxy_rejects_non_http_and_userinfo() {
    let client = reqwest::Client::new();
    assert!(fetch_image(&client, "ftp://x/y.png", "").await.is_err());
    assert!(fetch_image(&client, "https://u:p@x/y.png", "").await.is_err());
}

#[tokio::test]
async fn image_proxy_rejects_over_5mb() {
    let server = MockServer::start().await;
    let big = vec![0u8; 6 * 1024 * 1024];
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(big).insert_header("content-type", "image/png"))
        .mount(&server)
        .await;
    let client = reqwest::Client::new();
    let e = fetch_image(&client, &format!("{}/big.png", server.uri()), "").await;
    assert!(e.is_err());
}