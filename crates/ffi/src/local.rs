// SPDX-License-Identifier: GPL-3.0-only
//! Loopback servers the player and the phone-remote talk to.
//!
//! The engine owns the protocol side of these three surfaces (bounded CENC
//! stream decryption, the allowlisted image fetch and the LAN phone-input form);
//! this module gives each one a real listener, a lifecycle and — for images — a
//! bounded disk cache so the TV never hot-loops the CDN.

use std::net::SocketAddr;
use std::path::Path;
use std::sync::{Arc, Mutex};

use anyhow::{Context, Result};
use axum::extract::{Query, State};
use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use redfruit_engine::local_srv::image_proxy::ImageCache;
use redfruit_engine::local_srv::{
    start_phone_input, stream_router, PhoneInputSession, PhonePick, PhoneQuery, PhoneResultItem,
    StreamSlots, IMAGE_REFERER,
};
use serde::Deserialize;

use crate::dto::{PhoneInputPickDto, PhoneInputPollDto, PhoneInputQueryDto, PhoneResultItemDto};
use tokio::net::TcpListener;
use tokio::sync::broadcast::error::TryRecvError;
use tokio::sync::{broadcast, oneshot};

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

/// Router for the decrypted stream proxy, served at `/stream/{token}`.
pub fn stream_server(slots: StreamSlots) -> Router {
    stream_router(slots)
}

// ---------------------------------------------------------------- image proxy

struct ImageState {
    client: reqwest::Client,
    cache: Arc<ImageCache>,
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
    match state
        .cache
        .load(&state.client, &params.u, IMAGE_REFERER)
        .await
    {
        Ok(image) => image_response(image.bytes, image.content_type),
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
            (
                header::CACHE_CONTROL,
                "public, max-age=2592000, immutable".to_string(),
            ),
        ],
        bytes,
    )
        .into_response()
}

/// The image proxy for one cache directory, plus the byte accounting `clear` and
/// `diagnostics` report.
pub struct ImageProxy {
    server: Server,
    /// One handle, shared with the router: the accounting side must observe the
    /// writes the serving side makes (the LRU index lives in this struct).
    cache: Arc<ImageCache>,
}

impl ImageProxy {
    pub async fn start(client: redfruit_engine::http::HttpClient, cache_dir: &Path) -> Result<Self> {
        // Covers get their own bounded cache, independent of the general image
        // cache so a full video/session cache never evicts poster art.
        let cache = Arc::new(ImageCache::new_cover(cache_dir));
        let state = Arc::new(ImageState {
            client,
            cache: cache.clone(),
        });
        let server = Server::start(image_router(state), "127.0.0.1:0").await?;
        Ok(Self { server, cache })
    }

    /// Rewrite an upstream image URL into a loopback URL.
    pub fn url_for(&self, raw: &str) -> String {
        format!("{}?u={}", self.server.url("/img"), urlencoding::encode(raw))
    }

    pub async fn bytes_on_disk(&self) -> u64 {
        self.cache.total_bytes().await
    }

    /// Delete every cached image; returns the bytes freed.
    pub async fn clear(&self) -> u64 {
        self.cache.clear().await
    }
}

// ----------------------------------------------------------------- phone input

/// One phone-input session: a listener, its one-use token and the queries the
/// phone submitted.
pub struct PhoneInput {
    pub token: String,
    pub url: String,
    /// LAN address this listener was started for; the FFI reuses a live
    /// listener when the caller asks for the same address again so a phone
    /// bookmark keeps working across UI rebuilds.
    pub lan_ipv4: String,
    session: PhoneInputSession,
    queries: Mutex<broadcast::Receiver<PhoneQuery>>,
    picks: Mutex<broadcast::Receiver<PhonePick>>,
}

impl PhoneInput {
    pub async fn start(lan_ipv4: &str) -> Result<Self> {
        let lan_ipv4 = lan_ipv4.trim();
        let session = start_phone_input(lan_ipv4)
            .await
            .map_err(|error| anyhow::anyhow!(error.to_string()))?;
        let queries = Mutex::new(session.subscribe_queries());
        let picks = Mutex::new(session.subscribe_picks());
        Ok(Self {
            token: session.token().to_string(),
            url: session.url().to_string(),
            lan_ipv4: lan_ipv4.to_string(),
            session,
            queries,
            picks,
        })
    }

    /// Drain both channels and return the most recent query and pick.
    ///
    /// A slow UI polls less often than a user types, so intermediate queries
    /// are dropped in favour of the latest one rather than replayed one per
    /// frame. The same holds for taps: only the newest pick matters. Lagged
    /// notifications are part of that drain, not an error.
    pub fn poll(&self) -> Option<PhoneInputPollDto> {
        let query = match self.queries.lock() {
            Ok(mut queries) => {
                let mut latest = None;
                loop {
                    match queries.try_recv() {
                        Ok(value) => latest = Some(value),
                        Err(TryRecvError::Empty | TryRecvError::Closed) => break,
                        Err(TryRecvError::Lagged(_)) => continue,
                    }
                }
                latest
            }
            Err(_) => None,
        };
        let pick = match self.picks.lock() {
            Ok(mut picks) => {
                let mut latest = None;
                loop {
                    match picks.try_recv() {
                        Ok(value) => latest = Some(value),
                        Err(TryRecvError::Empty | TryRecvError::Closed) => break,
                        Err(TryRecvError::Lagged(_)) => continue,
                    }
                }
                latest
            }
            Err(_) => None,
        };
        if query.is_none() && pick.is_none() {
            return None;
        }
        Some(PhoneInputPollDto {
            query: query.map(|PhoneQuery { seq, query }| PhoneInputQueryDto { seq, query }),
            pick: pick.map(|PhonePick { series_id, title, first_episode_id }| {
                PhoneInputPickDto {
                    series_id,
                    title,
                    first_episode_id,
                }
            }),
        })
    }

    /// Answer the phone page's outstanding query.
    ///
    /// Returns `false` when `seq` is stale: the phone has since started another
    /// search, so these results belong to a keyword the user replaced.
    pub async fn publish_results(
        &self,
        seq: u32,
        items: Vec<PhoneResultItemDto>,
        error: Option<String>,
    ) -> bool {
        let items = items
            .into_iter()
            .map(|item| PhoneResultItem {
                series_id: item.series_id,
                title: item.title,
                cover_url: item.cover_url,
                episode_count: item.episode_count,
                first_episode_id: item.first_episode_id,
            })
            .collect();
        self.session.publish_results(seq, items, error).await
    }

    pub async fn stop(self) {
        self.session.stop().await;
    }
}
