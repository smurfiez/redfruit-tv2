// SPDX-License-Identifier: GPL-3.0-only
//! Loopback servers the player and the phone-remote talk to.
//!
//! The engine already owns the protocol side of these three surfaces (CENC
//! stream decryption, the referer-checked image fetch and the phone-input form);
//! this module gives each one a real listener, a lifecycle and — for images — a
//! disk cache so the TV never hot-loops the CDN.

use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use anyhow::{Context, Result};
use axum::extract::{Query, State};
use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use redfruit_engine::local_srv::image_proxy::fetch_image;
use redfruit_engine::local_srv::{phone_router, stream_router, StreamState};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use tokio::net::TcpListener;
use tokio::sync::oneshot;

/// A bound axum server that stops when its owner drops or calls [`Server::stop`].
pub struct Server {
    addr: SocketAddr,
    stop: Option<oneshot::Sender<()>>,
    task: Option<tokio::task::JoinHandle<()>>,
}

impl Server {
    /// Bind `bind` (e.g. `127.0.0.1:0`) and serve `router` in the background.
    pub async fn start(router: Router, bind: &str) -> Result<Self> {
        let listener = TcpListener::bind(bind)
            .await
            .with_context(|| format!("cannot bind {bind}"))?;
        let addr = listener.local_addr().context("no local address")?;
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(async move {
            let served = axum::serve(listener, router).with_graceful_shutdown(async move {
                let _ = stopped.await;
            });
            if let Err(error) = served.await {
                eprintln!("redfruit: local server stopped: {error}");
            }
        });
        Ok(Self {
            addr,
            stop: Some(stop),
            task: Some(task),
        })
    }

    /// Loopback URL for `path` (always starts with `/`).
    pub fn url(&self, path: &str) -> String {
        format!("http://{}{}", self.addr, path)
    }

    /// LAN URL for `path`, for the phone to reach. Falls back to loopback when
    /// the caller's address is not a usable IPv4 literal.
    pub fn lan_url(&self, host: &str, path: &str) -> String {
        let host = if host.parse::<std::net::Ipv4Addr>().is_ok() {
            host
        } else {
            "127.0.0.1"
        };
        format!("http://{host}:{}{}", self.addr.port(), path)
    }

    /// Stop serving and wait for the listener to close.
    pub async fn stop(mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(task) = self.task.take() {
            let _ = task.await;
        }
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        // A dropped handle must not leave a listener alive.
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(task) = self.task.take() {
            task.abort();
        }
    }
}

/// Decrypted stream state, served at `/stream?range=bytes=start-end`.
pub fn stream_server(state: StreamState) -> Router {
    stream_router(state)
}

// ---------------------------------------------------------------- image proxy

struct ImageState {
    client: redfruit_engine::http::HttpClient,
    dir: PathBuf,
}

#[derive(Deserialize)]
struct ImageParams {
    /// The original absolute https URL, percent-encoded by the caller.
    u: String,
}

/// Serve `GET /img?u=<encoded https url>` from the on-disk cache, fetching on miss.
fn image_router(state: Arc<ImageState>) -> Router {
    Router::new()
        .route("/img", get(serve_image))
        .with_state(state)
}

async fn serve_image(
    State(state): State<Arc<ImageState>>,
    Query(params): Query<ImageParams>,
) -> Response {
    let key = cache_key(&params.u);
    let bytes_path = state.dir.join(format!("{key}.bin"));
    let type_path = state.dir.join(format!("{key}.type"));

    if let (Ok(bytes), Ok(content_type)) =
        (tokio::fs::read(&bytes_path).await, tokio::fs::read_to_string(&type_path).await)
    {
        return image_response(bytes, content_type);
    }

    match fetch_image(&state.client, &params.u, "https://hongguoduanju.com/").await {
        Ok(image) => {
            // The cache is an optimisation: a disk failure must not break playback.
            if tokio::fs::create_dir_all(&state.dir).await.is_ok() {
                let _ = tokio::fs::write(&bytes_path, &image.bytes).await;
                let _ = tokio::fs::write(&type_path, &image.content_type).await;
            }
            image_response(image.bytes, image.content_type)
        }
        Err(error) => (
            StatusCode::BAD_GATEWAY,
            [(header::CACHE_CONTROL, "no-store")],
            error.to_string(),
        )
            .into_response(),
    }
}

fn image_response(bytes: Vec<u8>, content_type: String) -> Response {
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, content_type),
            (header::CACHE_CONTROL, "public, max-age=86400".to_string()),
        ],
        bytes,
    )
        .into_response()
}

fn cache_key(url: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(url.as_bytes());
    hex::encode(hasher.finalize())
}

/// The image proxy for one cache directory, plus the byte accounting `clear` and
/// `diagnostics` report.
pub struct ImageProxy {
    server: Server,
    dir: PathBuf,
}

impl ImageProxy {
    pub async fn start(
        client: redfruit_engine::http::HttpClient,
        cache_dir: &Path,
    ) -> Result<Self> {
        let dir = cache_dir.join("images");
        let state = Arc::new(ImageState {
            client,
            dir: dir.clone(),
        });
        let server = Server::start(image_router(state), "127.0.0.1:0").await?;
        Ok(Self { server, dir })
    }

    /// Rewrite an upstream image URL into a loopback URL.
    pub fn url_for(&self, raw: &str) -> String {
        format!(
            "{}?u={}",
            self.server.url("/img"),
            urlencoding::encode(raw)
        )
    }

    pub async fn bytes_on_disk(&self) -> u64 {
        cache_bytes(&self.dir).await
    }

    /// Delete every cached image; returns the bytes freed.
    pub async fn clear(&self) -> u64 {
        let freed = cache_bytes(&self.dir).await;
        match tokio::fs::read_dir(&self.dir).await {
            Ok(mut entries) => {
                while let Ok(Some(entry)) = entries.next_entry().await {
                    let _ = tokio::fs::remove_file(entry.path()).await;
                }
            }
            Err(_) => return 0,
        }
        freed
    }

}

async fn cache_bytes(dir: &Path) -> u64 {
    let mut total = 0u64;
    let Ok(mut entries) = tokio::fs::read_dir(dir).await else {
        return 0;
    };
    while let Ok(Some(entry)) = entries.next_entry().await {
        if let Ok(meta) = entry.metadata().await {
            if meta.is_file() {
                total += meta.len();
            }
        }
    }
    total
}

// ----------------------------------------------------------------- phone input

/// One phone-input session: a listener, its one-use token and the query the
/// phone submitted.
pub struct PhoneInput {
    pub token: String,
    pub url: String,
    server: Server,
    pending: Arc<std::sync::Mutex<Option<String>>>,
}

impl PhoneInput {
    pub async fn start(lan_ipv4: &str) -> Result<Self> {
        let token = random_token();
        let pending = Arc::new(std::sync::Mutex::new(None));
        let sink = pending.clone();
        let (router, _state) = phone_router(
            token.clone(),
            Arc::new(move |query: Option<String>, _: Option<String>| {
                if let Some(query) = query {
                    if let Ok(mut slot) = sink.lock() {
                        *slot = Some(query);
                    }
                }
            }),
        );
        let server = Server::start(router, "0.0.0.0:0").await?;
        let url = server.lan_url(lan_ipv4, &format!("/{token}"));
        Ok(Self {
            token,
            url,
            server,
            pending,
        })
    }

    /// Take the submitted query, if the phone has sent one.
    pub fn poll(&self) -> Option<String> {
        self.pending.lock().ok().and_then(|mut slot| slot.take())
    }

    pub async fn stop(self) {
        self.server.stop().await;
    }
}

fn random_token() -> String {
    use rand::RngCore;
    let mut bytes = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut bytes);
    hex::encode(bytes)
}
