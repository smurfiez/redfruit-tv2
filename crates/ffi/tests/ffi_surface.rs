// SPDX-License-Identifier: GPL-3.0-only
//! Offline FFI surface tests.
//!
//! The crate exposes one typed function per `EngineApi` method. These tests
//! install a fake engine through the seam and prove every typed function is
//! actually dispatchable — there is no JSON dispatcher and no generic
//! `call(method, args)` left on the boundary.

use std::sync::{Arc, Mutex};

use redfruit_ffi::dto::*;
use redfruit_ffi::engine::{set_engine_for_testing, BoxFuture, EngineApi};

/// Deterministic fake engine: answers every method, records the call order and
/// can be told to fail one method so error propagation stays covered.
#[derive(Debug, Default)]
struct FakeEngine {
    calls: Mutex<Vec<&'static str>>,
    fail: Option<&'static str>,
}

impl FakeEngine {
    fn gate(&self, name: &'static str) -> anyhow::Result<()> {
        self.calls.lock().expect("call log").push(name);
        match self.fail {
            Some(failing) if failing == name => anyhow::bail!("{name} is configured to fail"),
            _ => Ok(()),
        }
    }

    fn called(&self) -> Vec<&'static str> {
        self.calls.lock().expect("call log").clone()
    }
}

fn card(id: &str, title: &str) -> SeriesCardDto {
    SeriesCardDto {
        id: id.into(),
        title: title.into(),
        cover_url: format!("https://cdn.test/{id}.jpg"),
        badge: "热播".into(),
        tags: vec!["都市".into()],
        episode_count: 3,
        first_episode_id: Some(format!("{id}-e1")),
        ..Default::default()
    }
}

fn page(items: Vec<SeriesCardDto>, page: i32) -> CatalogPageDto {
    CatalogPageDto {
        items,
        page,
        next_cursor: None,
        has_more: false,
    }
}

/// Boilerplate remover: records the method name, then runs the body.
macro_rules! method {
    ($self:ident, $name:literal, || $body:expr) => {{
        let gate = $self.gate($name);
        Box::pin(async move {
            gate?;
            Ok($body)
        })
    }};
    ($self:ident, $name:literal, |$($arg:ident),*| $body:expr) => {{
        $(let _ = $arg;)*
        let gate = $self.gate($name);
        Box::pin(async move {
            gate?;
            Ok($body)
        })
    }};
}

impl EngineApi for FakeEngine {
    fn init(
        &self,
        cache_dir: String,
        stored: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<EngineInitDto>> {
        method!(self, "init", |cache_dir, stored| EngineInitDto {
            device_id: "333".into(),
            install_id: "444".into(),
            cache_dir,
        })
    }

    fn home_feed(
        &self,
        page_number: i32,
        cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        method!(self, "home_feed", |page_number, cursor| page(
            vec![card("1004", "Fake Drama")],
            page_number
        ))
    }

    fn discover_categories(&self) -> BoxFuture<'_, anyhow::Result<Vec<CategoryTabDto>>> {
        method!(self, "discover_categories", || vec![CategoryTabDto {
            id: "7".into(),
            label: "Drama".into(),
            topics: vec![TopicChipDto {
                id: "t1".into(),
                label: "Romance".into(),
            }],
        }])
    }

    fn discover_feed(
        &self,
        category_id: String,
        topic_id: Option<String>,
        page_number: i32,
        cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        method!(
            self,
            "discover_feed",
            |category_id, topic_id, page_number, cursor| page(
                vec![card(&category_id, "Category Pick")],
                page_number
            )
        )
    }

    fn discover_filtered(
        &self,
        selections: Vec<DiscoverFilterSelectionDto>,
        page_number: i32,
        cursor: Option<String>,
        force_refresh: bool,
    ) -> BoxFuture<'_, anyhow::Result<DiscoverFilteredPageDto>> {
        method!(
            self,
            "discover_filtered",
            |selections, page_number, cursor, force_refresh| DiscoverFilteredPageDto {
                page: page_number,
                ..Default::default()
            }
        )
    }

    fn search(
        &self,
        query: String,
        page_number: i32,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        method!(self, "search", |query, page_number| page(
            vec![card("s1", &query)],
            page_number
        ))
    }

    fn suggest(&self, query: String) -> BoxFuture<'_, anyhow::Result<Vec<String>>> {
        method!(self, "suggest", |query| vec![query])
    }

    fn ranking_boards(&self, outer: String) -> BoxFuture<'_, anyhow::Result<RankSelectorDto>> {
        method!(self, "ranking_boards", |outer| RankSelectorDto {
            outer_selected_id: outer.clone(),
            outer: vec![RankBoardDto {
                id: outer,
                label: "全部".into(),
                selected: true,
            }],
            inner: vec![RankBoardDto {
                id: "ranklist_hot_sc".into(),
                label: "推荐榜".into(),
                selected: true,
            }],
        })
    }

    fn ranking(
        &self,
        board: String,
        sub_board: Option<String>,
        page_number: i32,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        method!(self, "ranking", |board, sub_board, page_number| page(
            vec![card("r1", &board)],
            page_number
        ))
    }

    fn series_detail(&self, series_id: String) -> BoxFuture<'_, anyhow::Result<SeriesDetailDto>> {
        method!(self, "series_detail", |series_id| SeriesDetailDto {
            id: series_id.clone(),
            title: "Fake Drama".into(),
            total_episodes: 2,
            episodes: vec![
                EpisodeRefDto {
                    id: format!("{series_id}-e1"),
                    number: 1,
                    title: "One".into(),
                    duration_ms: Some(60_000),
                },
                EpisodeRefDto {
                    id: format!("{series_id}-e2"),
                    number: 2,
                    title: "Two".into(),
                    duration_ms: Some(60_000),
                },
            ],
            ..Default::default()
        })
    }

    fn related_works(
        &self,
        series_id: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<RelatedWorkDto>>> {
        method!(self, "related_works", |series_id| vec![RelatedWorkDto {
            series: card(&series_id, "Season Two"),
            season_number: Some(2),
            upcoming: false,
        }])
    }

    fn producer_works(
        &self,
        producer_id: String,
        producer_name: String,
        page_number: i32,
    ) -> BoxFuture<'_, anyhow::Result<CatalogPageDto>> {
        method!(
            self,
            "producer_works",
            |producer_id, producer_name, page_number| page(
                vec![card(&producer_id, &producer_name)],
                page_number
            )
        )
    }

    fn resolve_stream(
        &self,
        video_id: String,
        supports_hevc: bool,
        max_height: u32,
        speculative: bool,
    ) -> BoxFuture<'_, anyhow::Result<StreamLadderDto>> {
        method!(
            self,
            "resolve_stream",
            |video_id, supports_hevc, max_height, speculative| StreamLadderDto {
                renditions: vec![StreamRenditionDto {
                    url: format!("https://cdn.test/{video_id}.mp4"),
                    quality: format!("{max_height}p"),
                    key: "00ff".into(),
                    backup_url: None,
                }],
                selected_index: 0,
            }
        )
    }

    fn start_stream_proxy(
        &self,
        video_id: String,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<ActiveStreamDto>> {
        method!(
            self,
            "start_stream_proxy",
            |video_id, max_quality, supports_hevc, max_height| ActiveStreamDto {
                token: format!("token-{video_id}"),
                local_url: "http://127.0.0.1:9/stream".into(),
                quality: format!("{max_quality}p"),
            }
        )
    }

    fn prewarm_stream_proxy(
        &self,
        video_id: String,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(
            self,
            "prewarm_stream_proxy",
            |video_id, max_quality, supports_hevc, max_height| ()
        )
    }

    fn preload_stream_proxy(
        &self,
        video_id: String,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(
            self,
            "preload_stream_proxy",
            |video_id, max_quality, supports_hevc, max_height| ()
        )
    }

    fn preload_streams_proxy(
        &self,
        video_ids: Vec<String>,
        max_quality: i32,
        supports_hevc: bool,
        max_height: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(
            self,
            "preload_streams_proxy",
            |video_ids, max_quality, supports_hevc, max_height| ()
        )
    }

    fn cancel_stream_preload(&self) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(self, "cancel_stream_preload", || ())
    }

    fn stop_stream_proxy(&self, token: String) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(self, "stop_stream_proxy", |token| ())
    }

    fn image_proxy_url(&self, raw_https_url: String) -> BoxFuture<'_, anyhow::Result<String>> {
        method!(self, "image_proxy_url", |raw_https_url| format!(
            "http://127.0.0.1:9/img?u={raw_https_url}"
        ))
    }

    fn start_phone_input(
        &self,
        lan_ipv4: String,
    ) -> BoxFuture<'_, anyhow::Result<PhoneInputSessionDto>> {
        method!(self, "start_phone_input", |lan_ipv4| PhoneInputSessionDto {
            token: "phone-token".into(),
            url: format!("http://{lan_ipv4}:8080/"),
        })
    }

    fn poll_phone_input(
        &self,
        token: String,
    ) -> BoxFuture<'_, anyhow::Result<Option<PhoneInputPollDto>>> {
        method!(self, "poll_phone_input", |token| Some(PhoneInputPollDto {
            query: Some(PhoneInputQueryDto {
                seq: 1,
                query: format!("typed-{token}"),
            }),
            pick: None,
        }))
    }

    fn publish_phone_results(
        &self,
        token: String,
        seq: u32,
        items: Vec<PhoneResultItemDto>,
        error: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<bool>> {
        method!(self, "publish_phone_results", |token, seq, items, error| true)
    }

    fn stop_phone_input(&self) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(self, "stop_phone_input", || ())
    }

    fn comments(
        &self,
        series_id: String,
        episode_id: String,
        cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<CommentPageDto>> {
        method!(self, "comments", |series_id, episode_id, cursor| {
            CommentPageDto {
                comments: vec![CommentDto {
                    id: format!("{series_id}-{episode_id}-c1"),
                    user_name: "Fan".into(),
                    text: "great".into(),
                    likes: 3,
                    created_at_ms: 1_700_000_000_000,
                }],
                next_cursor: None,
                at_end: true,
            }
        })
    }

    fn timed_danmaku(
        &self,
        series_id: String,
        episode_id: String,
        start_ms: u64,
        duration_ms: u64,
        cursor: Option<String>,
    ) -> BoxFuture<'_, anyhow::Result<DanmakuWindowDto>> {
        method!(
            self,
            "timed_danmaku",
            |series_id, episode_id, start_ms, duration_ms, cursor| DanmakuWindowDto {
                items: vec![DanmakuDto {
                    id: format!("{series_id}-{episode_id}-d1"),
                    text: "lol".into(),
                    at_ms: start_ms,
                    color: Some("#00ff00".into()),
                }],
                next_cursor: Some("9000".into()),
                at_end: false,
            }
        )
    }

    fn qr_begin(&self) -> BoxFuture<'_, anyhow::Result<QrSessionDto>> {
        method!(self, "qr_begin", || QrSessionDto {
            session_token: "session".into(),
            qr_url: "https://passport.test/qr".into(),
            app_auth_url: "snssdk1128://auth".into(),
            expires_at_ms: 1_700_000_000_000,
        })
    }

    fn qr_poll(&self, session_token: String) -> BoxFuture<'_, anyhow::Result<QrStatusDto>> {
        method!(self, "qr_poll", |session_token| QrStatusDto {
            state: "authorized".into(),
            credentials_json: Some(format!("cookie={session_token}")),
        })
    }

    fn account_profile(
        &self,
        credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<AccountProfileDto>> {
        method!(self, "account_profile", |credentials_json| {
            AccountProfileDto {
                user_id: "u1".into(),
                name: "Viewer".into(),
                avatar_url: "https://cdn.test/avatar.jpg".into(),
            }
        })
    }

    fn cloud_favorites(
        &self,
        credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<SeriesCardDto>>> {
        method!(self, "cloud_favorites", |credentials_json| vec![card(
            "f1",
            "Favourite"
        )])
    }

    fn cloud_history(
        &self,
        credentials_json: String,
    ) -> BoxFuture<'_, anyhow::Result<Vec<CloudProgressDto>>> {
        method!(self, "cloud_history", |credentials_json| vec![
            CloudProgressDto {
                series_id: "h1".into(),
                episode_id: "h1-e1".into(),
                vid_index: 1,
                current_play_ms: 1_000,
                total_ms: 2_000,
                progress_rate: 0.5,
                read_timestamp_ms: 1_700_000_000_000,
                title: "History One".into(),
                cover_url: "https://cdn.test/h1.jpg".into(),
            }
        ])
    }

    fn cloud_reservations(
        &self,
        credentials_json: String,
        online: bool,
    ) -> BoxFuture<'_, anyhow::Result<Vec<SeriesCardDto>>> {
        method!(self, "cloud_reservations", |credentials_json, online| vec![
            card("v1", "Upcoming")
        ])
    }

    fn set_cloud_favorite(
        &self,
        credentials_json: String,
        series_id: String,
        add: bool,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(
            self,
            "set_cloud_favorite",
            |credentials_json, series_id, add| ()
        )
    }

    fn reserve_upcoming(
        &self,
        credentials_json: String,
        series_id: String,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(self, "reserve_upcoming", |credentials_json, series_id| ())
    }

    fn upload_cloud_progress(
        &self,
        credentials_json: String,
        progress: CloudProgressDto,
        episode_count: u32,
    ) -> BoxFuture<'_, anyhow::Result<()>> {
        method!(
            self,
            "upload_cloud_progress",
            |credentials_json, progress, episode_count| ()
        )
    }

    fn reset_device_identity(&self) -> BoxFuture<'_, anyhow::Result<String>> {
        method!(self, "reset_device_identity", || "777".into())
    }

    fn diagnostics_snapshot(&self) -> BoxFuture<'_, anyhow::Result<DiagnosticsDto>> {
        method!(self, "diagnostics_snapshot", || DiagnosticsDto {
            device_id: "333".into(),
            app_version: "0.1.0".into(),
            cache_bytes: 4_096,
            cover_cache_bytes: 1_024,
            active_streams: 1,
            preload_events: Vec::new(),
        })
    }

    fn clear_image_cache(&self) -> BoxFuture<'_, anyhow::Result<u64>> {
        method!(self, "clear_image_cache", || 42u64)
    }

    fn clear_cover_cache(&self) -> BoxFuture<'_, anyhow::Result<u64>> {
        method!(self, "clear_cover_cache", || 24u64)
    }
}

static SEAM: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Tests share one process-global engine slot and environment, so they must not
/// run concurrently with each other. The lock is async so it can be held across
/// the awaited bridge calls without blocking the test runtime.
async fn seam() -> tokio::sync::MutexGuard<'static, ()> {
    SEAM.lock().await
}

fn install_fake() -> Arc<FakeEngine> {
    let fake = Arc::new(FakeEngine::default());
    set_engine_for_testing(fake.clone());
    fake
}

/// Every typed FFI function must reach the engine seam, return its typed value
/// and leave the call log in the same order the Dart seam uses.
#[tokio::test]
async fn every_typed_ffi_function_dispatches_through_the_seam() {
    use redfruit_ffi::api;

    let _guard = seam().await;
    let fake = install_fake();

    let init = api::init("/tmp/cache".into(), None).await.expect("init");
    assert_eq!(init.cache_dir, "/tmp/cache");
    assert_eq!(init.device_id, "333");

    let feed = api::home_feed(2, None).await.expect("home_feed");
    assert_eq!(feed.page, 2);
    assert_eq!(feed.items[0].title, "Fake Drama");

    let tabs = api::discover_categories()
        .await
        .expect("discover_categories");
    assert_eq!(tabs[0].topics[0].label, "Romance");

    let discover = api::discover_feed("7".into(), None, 1, None)
        .await
        .expect("discover_feed");
    assert_eq!(discover.items[0].title, "Category Pick");

    let searched = api::search("drama".into(), 1).await.expect("search");
    assert_eq!(searched.items[0].title, "drama");

    let suggestions = api::suggest("dr".into()).await.expect("suggest");
    assert_eq!(suggestions, vec!["dr".to_string()]);

    let boards = api::ranking_boards("all".into())
        .await
        .expect("ranking_boards");
    assert_eq!(boards.outer_selected_id, "all");
    assert_eq!(boards.inner[0].id, "ranklist_hot_sc");

    let ranked = api::ranking("hot".into(), Some("ranklist_hot_sc".into()), 1)
        .await
        .expect("ranking");
    assert_eq!(ranked.items[0].title, "hot");

    let detail = api::series_detail("s1".into())
        .await
        .expect("series_detail");
    assert_eq!(detail.episodes.len(), 2);
    assert_eq!(detail.episodes[1].id, "s1-e2");

    let related = api::related_works("s1".into())
        .await
        .expect("related_works");
    assert_eq!(related[0].season_number, Some(2));

    let produced = api::producer_works("p1".into(), "Studio".into(), 1)
        .await
        .expect("producer_works");
    assert_eq!(produced.items[0].title, "Studio");

    let ladder = api::resolve_stream("v1".into(), true, 1080, false)
        .await
        .expect("resolve_stream");
    assert_eq!(ladder.renditions[0].quality, "1080p");

    let stream = api::start_stream_proxy("v1".into(), 720, true, 1080)
        .await
        .expect("start_stream_proxy");
    assert_eq!(stream.token, "token-v1");
    assert_eq!(stream.local_url, "http://127.0.0.1:9/stream");

    api::prewarm_stream_proxy("v2".into(), 720, true, 1080)
        .await
        .expect("prewarm_stream_proxy");
    api::preload_stream_proxy("v3".into(), 720, true, 1080)
        .await
        .expect("preload_stream_proxy");
    api::preload_streams_proxy(vec!["v4".into(), "v5".into()], 720, true, 1080)
        .await
        .expect("preload_streams_proxy");
    api::cancel_stream_preload()
        .await
        .expect("cancel_stream_preload");
    api::stop_stream_proxy("token-v1".into())
        .await
        .expect("stop_stream_proxy");

    let proxied = api::image_proxy_url("https://cdn.test/a.jpg".into())
        .await
        .expect("image_proxy_url");
    assert!(proxied.contains("https://cdn.test/a.jpg"));

    let phone = api::start_phone_input("192.168.1.5".into())
        .await
        .expect("start_phone_input");
    assert_eq!(phone.url, "http://192.168.1.5:8080/");
    let typed = api::poll_phone_input("phone-token".into())
        .await
        .expect("poll_phone_input");
    assert_eq!(
        typed.expect("poll_phone_input").query.expect("query").query,
        "typed-phone-token"
    );
    let published = api::publish_phone_results(
        "phone-token".into(),
        1,
        vec![PhoneResultItemDto {
            series_id: "s1".into(),
            title: "Drama".into(),
            cover_url: "https://cdn.test/s1.jpg".into(),
            episode_count: 12,
            first_episode_id: "s1-e1".into(),
        }],
        None,
    )
    .await
    .expect("publish_phone_results");
    assert!(published);
    api::stop_phone_input().await.expect("stop_phone_input");

    let comments = api::comments("s1".into(), "e1".into(), None)
        .await
        .expect("comments");
    assert_eq!(comments.comments[0].user_name, "Fan");

    let danmaku = api::timed_danmaku("s1".into(), "e1".into(), 5_000, 10_000, None)
        .await
        .expect("timed_danmaku");
    assert_eq!(danmaku.items[0].at_ms, 5_000);
    assert_eq!(danmaku.next_cursor.as_deref(), Some("9000"));

    let session = api::qr_begin().await.expect("qr_begin");
    assert_eq!(session.session_token, "session");

    let status = api::qr_poll("session".into()).await.expect("qr_poll");
    assert_eq!(status.state, "authorized");

    let profile = api::account_profile("cookie=abc".into())
        .await
        .expect("account_profile");
    assert_eq!(profile.user_id, "u1");

    let favorites = api::cloud_favorites("cookie=abc".into())
        .await
        .expect("cloud_favorites");
    assert_eq!(favorites[0].id, "f1");

    let history = api::cloud_history("cookie=abc".into())
        .await
        .expect("cloud_history");
    assert_eq!(history[0].vid_index, 1);

    let reservations = api::cloud_reservations("cookie=abc".into(), true)
        .await
        .expect("cloud_reservations");
    assert_eq!(reservations[0].title, "Upcoming");

    api::set_cloud_favorite("cookie=abc".into(), "f1".into(), true)
        .await
        .expect("set_cloud_favorite");
    api::reserve_upcoming("cookie=abc".into(), "v1".into())
        .await
        .expect("reserve_upcoming");
    api::upload_cloud_progress(
        "cookie=abc".into(),
        CloudProgressDto {
            series_id: "h1".into(),
            episode_id: "h1-e1".into(),
            vid_index: 1,
            current_play_ms: 1_000,
            total_ms: 2_000,
            progress_rate: 0.5,
            read_timestamp_ms: 1_700_000_000_000,
            title: "History One".into(),
            cover_url: "https://cdn.test/h1.jpg".into(),
        },
        12,
    )
    .await
    .expect("upload_cloud_progress");

    let device = api::reset_device_identity()
        .await
        .expect("reset_device_identity");
    assert_eq!(device, "777");

    let diagnostics = api::diagnostics_snapshot()
        .await
        .expect("diagnostics_snapshot");
    assert_eq!(diagnostics.active_streams, 1);

    let cleared = api::clear_image_cache().await.expect("clear_image_cache");
    assert_eq!(cleared, 42);

    assert_eq!(
        fake.called(),
        vec![
            "init",
            "home_feed",
            "discover_categories",
            "discover_feed",
            "search",
            "suggest",
            "ranking_boards",
            "ranking",
            "series_detail",
            "related_works",
            "producer_works",
            "resolve_stream",
            "start_stream_proxy",
            "prewarm_stream_proxy",
            "preload_stream_proxy",
            "preload_streams_proxy",
            "cancel_stream_preload",
            "stop_stream_proxy",
            "image_proxy_url",
            "start_phone_input",
            "poll_phone_input",
            "publish_phone_results",
            "stop_phone_input",
            "comments",
            "timed_danmaku",
            "qr_begin",
            "qr_poll",
            "account_profile",
            "cloud_favorites",
            "cloud_history",
            "cloud_reservations",
            "set_cloud_favorite",
            "reserve_upcoming",
            "upload_cloud_progress",
            "reset_device_identity",
            "diagnostics_snapshot",
            "clear_image_cache",
        ],
        "every EngineApi method must be reachable through a typed FFI function"
    );
}

/// Engine failures cross the boundary as errors, never as fabricated data.
#[tokio::test]
async fn typed_ffi_propagates_engine_errors() {
    use redfruit_ffi::api;

    let _guard = seam().await;
    let fake = Arc::new(FakeEngine {
        calls: Mutex::new(Vec::new()),
        fail: Some("clear_image_cache"),
    });
    set_engine_for_testing(fake.clone());

    let error = api::clear_image_cache()
        .await
        .expect_err("a failing engine must surface as an error");
    assert!(error.to_string().contains("configured to fail"));
    assert_eq!(fake.called(), vec!["clear_image_cache"]);
}

#[tokio::test]
async fn qr_poll_credentials_never_appear_in_debug() {
    let _guard = seam().await;
    let status = QrStatusDto {
        state: "authorized".into(),
        credentials_json: Some("super-secret-cookie".into()),
    };
    let rendered = format!("{status:?}");
    assert!(rendered.contains("[redacted]"));
    assert!(!rendered.contains("super-secret-cookie"));
}

#[tokio::test]
async fn ping_round_trips() {
    assert_eq!(redfruit_ffi::ping(), "pong");
}

// ---------------------------------------------------------------------------
// RealEngine: the live adapter, exercised against a local mock upstream.
// ---------------------------------------------------------------------------

use wiremock::matchers::{header, header_exists, method as http_method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

#[tokio::test]
async fn real_engine_fetches_and_parses_catalog_and_detail() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(http_method("GET"))
        .and(path("/reading/bookapi/bookmall/tab/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"code":0,"data":{"tab_item":[{"tab_type":16,"session_id":"sess-live",
              "cell_data":[{"cell_data":[{"video_data":[
                {"series_id":"1004","series_title":"Live Drama","series_cover":"https://cdn.test/c.jpg"}
              ]}]}]}]}}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(http_method("GET"))
        .and(path("/reading/bookapi/multi-detail/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"id":"1004","series_id":"9999","title":"Live Drama","total_episodes":1,
                "episodes":[{"id":"e1","number":1,"title":"One"}]}"#,
        ))
        .mount(&server)
        .await;
    std::env::set_var("REDFRUIT_API_BASE", server.uri());

    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");
    let feed = engine.home_feed(1, None).await.expect("home feed");
    assert_eq!(feed.items.len(), 1);
    assert_eq!(feed.items[0].title, "Live Drama");

    let detail = engine.series_detail("1004".into()).await.expect("detail");
    assert_eq!(detail.title, "Live Drama");
    assert_eq!(detail.episodes.len(), 1);
    assert_eq!(detail.id, "1004", "the requested book id is the identity");
}

#[tokio::test]
async fn real_engine_reports_unwired_operations_explicitly() {
    let _guard = seam().await;
    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");
    let error = engine
        .cloud_favorites("{}".into())
        .await
        .expect_err("a credentials blob without a cookie cannot reach the account API");
    assert!(error.to_string().contains("no cookie"), "got: {error}");
}

/// The discover/suggest/ranking/comment surfaces parse real upstream shapes.
#[tokio::test]
async fn real_engine_parses_discover_suggest_ranking_and_comments() {
    use wiremock::matchers::query_param;

    let _guard = seam().await;
    let server = MockServer::start().await;

    // Discover categories: signed GET category-front
    // (`data.category_tab_config.tab_list[]`).
    Mock::given(http_method("GET"))
        .and(path("/reading/bookapi/new_category/front/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {"category_tab_config": {"tab_list": [{
                "category_tab": 7, "tab_name": "Drama",
                "topics": [{"id": "t1", "label": "Romance"}]
            }]}}
        })))
        .mount(&server)
        .await;
    // Discover feed: signed POST landpage (`data.video_data[]`, `data.has_more`).
    Mock::given(http_method("POST"))
        .and(path("/reading/distribution/category/landpage/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "video_data": [{"series_id": "s9", "series_name": "Category Pick", "episode_cnt": 3}],
                "has_more": true,
                "next_offset": 3
            }
        })))
        .mount(&server)
        .await;
    Mock::given(http_method("GET"))
        .and(path("/reading/bookapi/search/suggest/v1/"))
        .and(query_param("q", "dr"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": {"suggest_words": ["drama", "dragon", "drama"]}
        })))
        .mount(&server)
        .await;
    Mock::given(http_method("GET"))
        .and(path("/reading/bookapi/bookmall/cell/change/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {"kind": "hot-drama", "list": [{"series_id": "2002", "series_title": "Ranked One"}]}
        })))
        .mount(&server)
        .await;
    // Timed danmaku: the live-verified commentapi read (`08-LIVE-FIXES-LOG.md`
    // Stage 19) — POST with the episode in the path and the `CommentSignature`
    // header set (X-Gorgon at minimum).
    Mock::given(http_method("POST"))
        .and(path("/novel/commentapi/comment/list/e1/v1/"))
        .and(header("Comment-Source", "601"))
        .and(header_exists("x-gorgon"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "extra": {"next_query_danmaku_list_time": 9000},
                "data_list": [{"comment": {
                    "comment_id": "d1",
                    "common": {"group_id": "e1", "status": 1, "content": {"text": "lol"}},
                    "expand": {"offset_time": 1200}
                }}]
            }
        })))
        .mount(&server)
        .await;
    // App comments: same path/headers, `Comment-Source: 4`.
    Mock::given(http_method("POST"))
        .and(path("/novel/commentapi/comment/list/e1/v1/"))
        .and(header("Comment-Source", "4"))
        .and(header_exists("x-gorgon"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "common_list_info": {"cursor": "next", "has_more": true},
                "data_list": [{"comment": {
                    "comment_id": "c1",
                    "common": {
                        "group_id": "e1", "status": 1,
                        "content": {"text": "great"},
                        "user_info": {"base_info": {"user_name": "Fan"}}
                    },
                    "expand": {"book_id": "s1"},
                    "stat": {"digg_count": 3}
                }}]
            }
        })))
        .mount(&server)
        .await;

    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");

    let tabs = engine.discover_categories().await.expect("categories");
    assert_eq!(1, tabs.len());
    assert_eq!("Drama", tabs[0].label);
    assert_eq!("Romance", tabs[0].topics[0].label);

    let page = engine
        .discover_feed("7".into(), None, 1, None)
        .await
        .expect("discover feed");
    assert_eq!("Category Pick", page.items[0].title);
    assert!(page.has_more);

    let terms = engine.suggest("dr".into()).await.expect("suggest");
    assert_eq!(vec!["drama".to_string(), "dragon".to_string()], terms);

    let ranked = engine
        .ranking("hot_drama".into(), None, 1)
        .await
        .expect("ranking");
    assert_eq!("Ranked One", ranked.items[0].title);

    let comments = engine
        .comments("s1".into(), "e1".into(), None)
        .await
        .expect("comments");
    assert_eq!(1, comments.comments.len());
    assert_eq!("Fan", comments.comments[0].user_name);
    assert_eq!(3, comments.comments[0].likes);
    assert!(!comments.at_end);

    let danmaku = engine
        .timed_danmaku("s1".into(), "e1".into(), 1000, 10000, None)
        .await
        .expect("danmaku");
    assert_eq!("lol", danmaku.items[0].text);
    assert_eq!(1200, danmaku.items[0].at_ms);
    assert_eq!(Some("9000".to_string()), danmaku.next_cursor);
    assert!(!danmaku.at_end);
}

#[tokio::test]
async fn real_engine_diagnostics_are_offline_safe() {
    let _guard = seam().await;
    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");
    let snapshot = engine.diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(snapshot.app_version, env!("CARGO_PKG_VERSION"));
    assert_eq!(snapshot.active_streams, 0);
}

/// Cache files written by a previous launch must be visible and clearable from
/// Settings before the first image request of this session starts the proxy
/// (plan §4.3): `init(cache_dir)` rebinding must not blind the diagnostics to
/// pre-existing on-disk data.
#[tokio::test]
async fn diagnostics_and_clear_see_preexisting_disk_cache_before_proxy_starts() {
    let _guard = seam().await;
    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");

    // Seed `<cache_dir>/img_cache` the way a previous session left it.
    let dir = tempfile::tempdir().unwrap();
    let img_dir = dir.path().join("img_cache");
    tokio::fs::create_dir_all(&img_dir).await.unwrap();
    tokio::fs::write(img_dir.join("seed.bin"), vec![0u8; 128])
        .await
        .unwrap();

    engine
        .init(dir.path().to_string_lossy().to_string(), None)
        .await
        .expect("init");

    // No proxy was started, so diagnostics fall back to the disk accounting…
    let snapshot = engine.diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(128, snapshot.cache_bytes);

    // …and clear still frees the seeded bytes.
    let freed = engine.clear_image_cache().await.expect("clear");
    assert_eq!(128, freed);
    let snapshot = engine.diagnostics_snapshot().await.expect("diagnostics");
    assert_eq!(0, snapshot.cache_bytes);
}

#[tokio::test]
async fn series_detail_cache_hits_once_and_clears_on_reset_device_identity() {
    let _guard = seam().await;
    let server = MockServer::start().await;
    Mock::given(http_method("GET"))
        .and(path("/reading/bookapi/multi-detail/v1/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"id":"1004","series_id":"9999","title":"Live Drama","total_episodes":1,
                "episodes":[{"id":"e1","number":1,"title":"One"}]}"#,
        ))
        .mount(&server)
        .await;
    Mock::given(http_method("POST"))
        .and(path("/service/2/device_register/"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"device_id":"1905892595378491","install_id":"1905892595382587","device_token":"t"}"#,
        ))
        .mount(&server)
        .await;

    std::env::set_var("REDFRUIT_API_BASE", server.uri());
    std::env::set_var(
        "REDFRUIT_DEVICE_BASE",
        format!("{}/service/2/device_register/", server.uri()),
    );

    let engine = redfruit_ffi::real_engine::RealEngine::new().expect("engine");
    let first = engine.series_detail("1004".into()).await.expect("first detail");
    let second = engine
        .series_detail("1004".into())
        .await
        .expect("cached detail");
    assert_eq!(first, second);
    assert_eq!(first.id, "1004", "the requested book id is the identity");
    assert_eq!(second.id, "1004", "the cached detail keeps the book id");

    let detail_hits = |reqs: Vec<wiremock::Request>| {
        reqs.into_iter()
            .filter(|req| req.url.path() == "/reading/bookapi/multi-detail/v1/")
            .count()
    };
    assert_eq!(
        1,
        detail_hits(server.received_requests().await.expect("requests"))
    );

    engine.reset_device_identity().await.expect("reset identity");
    let third = engine
        .series_detail("1004".into())
        .await
        .expect("refetched detail");
    assert_eq!(first, third);
    assert_eq!(third.id, "1004", "the refetched detail keeps the book id");
    assert_eq!(
        2,
        detail_hits(server.received_requests().await.expect("requests"))
    );

    std::env::remove_var("REDFRUIT_API_BASE");
    std::env::remove_var("REDFRUIT_DEVICE_BASE");
}
