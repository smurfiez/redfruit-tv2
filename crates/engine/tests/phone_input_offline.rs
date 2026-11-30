// SPDX-License-Identifier: GPL-3.0-only
// Task 6 verification: LAN phone-input server (offline, loopback).

use redfruit_engine::local_srv::phone_input::{router, SSDP_DESCRIPTION};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

async fn spawn(token: &str) -> (String, Arc<AtomicUsize>, Arc<std::sync::Mutex<Option<String>>>) {
    let hits = Arc::new(AtomicUsize::new(0));
    let got = Arc::new(std::sync::Mutex::new(None));
    let h2 = hits.clone();
    let g2 = got.clone();
    let (app, _state) = router(
        token.to_string(),
        Arc::new(move |q, _e| {
            h2.fetch_add(1, Ordering::SeqCst);
            *g2.lock().unwrap() = q;
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    (format!("http://{addr}"), hits, got)
}

#[tokio::test]
async fn phone_input_form_and_submit() {
    let (base, hits, got) = spawn("tok123").await;
    let client = reqwest::Client::new();

    let form = client.get(format!("{base}/tok123")).send().await.unwrap();
    assert_eq!(200, form.status().as_u16());
    let body = form.text().await.unwrap();
    assert!(body.contains("tok123/submit"));

    let resp = client
        .post(format!("{base}/tok123/submit"))
        .header("content-type", "application/x-www-form-urlencoded")
        .body("query=%E4%B8%8D%E9%9C%B8%E8%AE%93")
        .send()
        .await
        .unwrap();
    assert_eq!(200, resp.status().as_u16());
    assert_eq!(1, hits.load(Ordering::SeqCst));
    assert_eq!("不霸讓", got.lock().unwrap().clone().unwrap());

    // One-use: second submit is 410.
    let again = client
        .post(format!("{base}/tok123/submit"))
        .body("query=x")
        .send()
        .await
        .unwrap();
    assert_eq!(410, again.status().as_u16());
}

#[tokio::test]
async fn phone_input_wrong_token_404() {
    let (base, _h, _g) = spawn("tok999").await;
    let client = reqwest::Client::new();
    let r = client.get(format!("{base}/wrong")).send().await.unwrap();
    assert_eq!(404, r.status().as_u16());
}

#[test]
fn ssdp_description_is_well_formed() {
    assert!(SSDP_DESCRIPTION.contains("<root"));
    assert!(SSDP_DESCRIPTION.contains("Redfruit TV"));
}