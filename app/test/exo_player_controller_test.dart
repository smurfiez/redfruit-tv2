// SPDX-License-Identifier: GPL-3.0-only
// ExoPlayerController TextureRegistry surface, rotation, aspect & HomeProxyImage tests.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/player/exo_player_controller.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';
import 'package:redfruit_tv/data/settings_store.dart' hide AspectMode;
import 'package:redfruit_tv/design/liquid_glass.dart';
import 'package:redfruit_tv/design/theme_tokens.dart';
import 'package:redfruit_tv/di.dart';
import 'package:redfruit_tv/features/home/home_hero_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel(ExoPlayerController.methodChannelName);
  const codec = StandardMethodCodec();

  void installChannelMocks({
    int returnedTextureId = 42,
    List<MethodCall>? recordedCalls,
  }) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(methodChannel, (MethodCall call) async {
      recordedCalls?.add(call);
      if (call.method == 'open') {
        return returnedTextureId;
      }
      return null;
    });
    messenger.setMockMessageHandler(
      ExoPlayerController.eventChannelName,
      (ByteData? message) async {
        final call = codec.decodeMethodCall(message);
        if (call.method == 'listen' || call.method == 'cancel') {
          return codec.encodeSuccessEnvelope(null);
        }
        return null;
      },
    );
  }

  void clearChannelMocks() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(methodChannel, null);
    messenger.setMockMessageHandler(
      ExoPlayerController.eventChannelName,
      null,
    );
  }

  Future<void> emitPlatformEvent(Map<String, Object?> payload) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    await messenger.handlePlatformMessage(
      ExoPlayerController.eventChannelName,
      codec.encodeSuccessEnvelope(payload),
      (_) {},
    );
  }

  tearDown(clearChannelMocks);

  testWidgets('non_android_renders_black_fallback_without_texture', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final controller = ExoPlayerController();
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await controller.dispose();
    });

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(builder: controller.buildVideoSurface),
      ),
    );

    expect(find.byType(AndroidView), findsNothing);
    expect(find.byType(Texture), findsNothing);
    final box = tester.widget<ColoredBox>(find.byType(ColoredBox));
    expect(box.color, const Color(0xFF000000));
  });

  testWidgets(
    'android_renders_texture_and_updates_rotation_aspect_and_pixel_ratio',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      installChannelMocks(returnedTextureId: 77, recordedCalls: calls);

      final controller = ExoPlayerController();
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        await controller.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 1280,
            height: 720,
            child: Builder(builder: controller.buildVideoSurface),
          ),
        ),
      );

      // Before open(), textureId is null: only the black ColoredBox is mounted.
      expect(find.byType(AndroidView), findsNothing);
      expect(find.byType(Texture), findsNothing);

      await controller.open('http://127.0.0.1:9000/stream.mp4');
      await tester.pump();

      // Cold start with textureId != null and 0x0 videoSize does NOT mount a
      // stretched 16x9 Texture before onVideoSizeChanged reports dimensions.
      expect(find.byType(Texture), findsNothing);

      // Emit a snapshot with non-square pixelRatio & video dimensions.
      await emitPlatformEvent(<String, Object?>{
        'state': 'playing',
        'positionMs': 1000,
        'durationMs': 30000,
        'bufferedMs': 5000,
        'width': 720,
        'height': 1280,
        'pixelRatio': 1.5,
        'textureId': 77,
        'droppedFrames': 0,
      });
      await tester.pump();

      final texture = tester.widget<Texture>(find.byType(Texture));
      expect(texture.textureId, 77);
      expect(texture.filterQuality, FilterQuality.low);

      final sizedVideo = tester.widget<SizedBox>(
        find.ancestor(of: find.byType(Texture), matching: find.byType(SizedBox)).first,
      );
      expect(sizedVideo.width, 720 * 1.5);
      expect(sizedVideo.height, 1280.0);
      expect(controller.current.videoSize, const Size(720, 1280));
      expect(controller.current.state, PlayerLifecycle.playing);

      // Rotation updates RotatedBox quarterTurns without tearing down Texture.
      await controller.setRotationDegrees(90);
      await tester.pump();
      expect(tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 1);

      await controller.setRotationDegrees(180);
      await tester.pump();
      expect(tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 2);

      await controller.setRotationDegrees(270);
      await tester.pump();
      expect(tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 3);

      // Aspect modes map cleanly onto FittedBox.
      expect(tester.widget<FittedBox>(find.byType(FittedBox)).fit, BoxFit.contain);

      await controller.setAspectMode(AspectMode.zoom);
      await tester.pump();
      expect(tester.widget<FittedBox>(find.byType(FittedBox)).fit, BoxFit.cover);

      await controller.setAspectMode(AspectMode.fill);
      await tester.pump();
      expect(tester.widget<FittedBox>(find.byType(FittedBox)).fit, BoxFit.fill);

      await controller.setAspectMode(AspectMode.fit);
      await tester.pump();
      expect(tester.widget<FittedBox>(find.byType(FittedBox)).fit, BoxFit.contain);

      expect(calls.where((c) => c.method == 'open'), hasLength(1));
      expect(calls.where((c) => c.method == 'setRotation'), hasLength(3));
      expect(calls.where((c) => c.method == 'setAspect'), hasLength(3));
    },
  );

  testWidgets('home_proxy_image_caches_future_until_raw_url_changes', (
    WidgetTester tester,
  ) async {
    final bridge = FakeBridge();
    final tick = ValueNotifier<int>(0);
    final url = ValueNotifier<String>('https://cdn.test/a.jpg');
    addTearDown(() {
      tick.dispose();
      url.dispose();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bridgeProvider.overrideWithValue(bridge)],
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ValueListenableBuilder<int>(
            valueListenable: tick,
            builder: (context, _, _) => ValueListenableBuilder<String>(
              valueListenable: url,
              builder: (context, currentUrl, _) =>
                  HomeProxyImage(rawUrl: currentUrl),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(bridge.callCount('image_proxy_url'), 1);

    // Unrelated parent rebuilds must reuse the cached future.
    tick.value += 1;
    await tester.pump();
    tick.value += 1;
    await tester.pump();
    expect(bridge.callCount('image_proxy_url'), 1);

    // Changing rawUrl resolves a fresh proxy URL.
    url.value = 'https://cdn.test/b.jpg';
    await tester.pump();
    expect(bridge.callCount('image_proxy_url'), 2);
  });

  testWidgets('liquid_glass_suspends_backdrop_filter_while_video_plays', (
    WidgetTester tester,
  ) async {
    final player = FakePlayerController();
    final store = SettingsStore(MapSettingsPersistence());
    addTearDown(player.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerControllerProvider.overrideWithValue(player),
          settingsStoreProvider.overrideWithValue(store),
        ],
        child: MaterialApp(
          theme: RedfruitTokens.themeData(AppThemePreset.midnight),
          home: const LiquidGlassSurface(
            child: SizedBox(width: 100, height: 40),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(BackdropFilter), findsOneWidget);

    player.emit(const PlayerSnapshot(state: PlayerLifecycle.playing));
    await tester.pump();
    await tester.pump();
    expect(find.byType(BackdropFilter), findsNothing);

    player.emit(const PlayerSnapshot(state: PlayerLifecycle.paused));
    await tester.pump();
    await tester.pump();
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets(
    'preserves_non_zero_video_size_when_buffering_reports_zero_size',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      installChannelMocks(returnedTextureId: 88);

      final controller = ExoPlayerController();
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        await controller.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 1280,
            height: 720,
            child: Builder(builder: controller.buildVideoSurface),
          ),
        ),
      );

      await controller.open('http://127.0.0.1:9000/ep1.mp4');
      await tester.pump();
      expect(find.byType(Texture), findsNothing);

      // First episode reports portrait 1080x1920.
      await emitPlatformEvent(<String, Object?>{
        'state': 'playing',
        'positionMs': 500,
        'durationMs': 60000,
        'bufferedMs': 5000,
        'width': 1080,
        'height': 1920,
        'pixelRatio': 1.0,
        'textureId': 88,
      });
      await tester.pump();

      final sizedPlaying = tester.widget<SizedBox>(
        find
            .ancestor(of: find.byType(Texture), matching: find.byType(SizedBox))
            .first,
      );
      expect(sizedPlaying.width, 1080.0);
      expect(sizedPlaying.height, 1920.0);

      // Episode switch emits buffering with 0x0; surface keeps 1080x1920.
      await emitPlatformEvent(<String, Object?>{
        'state': 'buffering',
        'positionMs': 0,
        'durationMs': 0,
        'bufferedMs': 0,
        'width': 0,
        'height': 0,
        'pixelRatio': 1.0,
        'textureId': 88,
      });
      await tester.pump();

      expect(find.byType(Texture), findsOneWidget);
      final sizedBuffering = tester.widget<SizedBox>(
        find
            .ancestor(of: find.byType(Texture), matching: find.byType(SizedBox))
            .first,
      );
      expect(sizedBuffering.width, 1080.0);
      expect(sizedBuffering.height, 1920.0);
    },
  );

  testWidgets(
    'home_hero_and_neighbour_posters_decode_with_cache_width_only',
    (WidgetTester tester) async {
      final bridge = FakeBridge();
      const card = SeriesCardDto(
        id: 's1',
        title: 'Drama 1',
        coverUrl: 'https://cdn.test/poster.jpg',
        badge: '10 ep',
        tags: <String>[],
        episodeCount: 10,
        firstEpisodeId: 'ep-1',
        upcoming: false,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [bridgeProvider.overrideWithValue(bridge)],
          child: MaterialApp(
            theme: RedfruitTokens.themeData(AppThemePreset.midnight),
            home: const Scaffold(
              body: Column(
                children: <Widget>[
                  HomeHeroCard(
                    card: card,
                    width: 640,
                    height: 360,
                  ),
                  HomeHeroNeighbour(
                    card: card,
                    width: 320,
                    height: 180,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(2));
      for (final image in images) {
        expect(image.image, isA<ResizeImage>());
        final resized = image.image as ResizeImage;
        expect(resized.width, isNotNull);
        expect(resized.height, isNull);
      }
    },
  );

  testWidgets(
    'build_video_surface_hides_texture_until_first_frame_renders',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      installChannelMocks(returnedTextureId: 91);

      final controller = ExoPlayerController();
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        await controller.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 1280,
            height: 720,
            child: Builder(builder: controller.buildVideoSurface),
          ),
        ),
      );

      await controller.open('http://127.0.0.1:9000/ep1.mp4');
      await tester.pump();
      // Right after open() the reused SurfaceTexture still holds the previous
      // video's last buffer: no Texture may be mounted yet.
      expect(find.byType(Texture), findsNothing);

      // Buffering with known dimensions but no first frame: still black.
      await emitPlatformEvent(<String, Object?>{
        'state': 'buffering',
        'positionMs': 0,
        'durationMs': 60000,
        'bufferedMs': 0,
        'width': 1920,
        'height': 1080,
        'pixelRatio': 1.0,
        'textureId': 91,
      });
      await tester.pump();
      expect(find.byType(Texture), findsNothing);

      // The decoder renders the first frame: only now may the Texture mount.
      await emitPlatformEvent(<String, Object?>{
        'state': 'playing',
        'positionMs': 500,
        'durationMs': 60000,
        'bufferedMs': 5000,
        'width': 1920,
        'height': 1080,
        'pixelRatio': 1.0,
        'textureId': 91,
        'hasFirstFrame': true,
      });
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);

      // A second open() must hide the stale frame again until the next
      // first frame arrives, even with textureId and size still known.
      await controller.open('http://127.0.0.1:9000/ep2.mp4');
      await tester.pump();
      expect(find.byType(Texture), findsNothing);

      await emitPlatformEvent(<String, Object?>{
        'state': 'playing',
        'positionMs': 0,
        'durationMs': 60000,
        'bufferedMs': 0,
        'width': 1920,
        'height': 1080,
        'pixelRatio': 1.0,
        'textureId': 91,
        'hasFirstFrame': true,
      });
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
    },
  );

  testWidgets('open_forwards_configured_decode_mode', (
    WidgetTester tester,
  ) async {
    final calls = <MethodCall>[];
    installChannelMocks(returnedTextureId: 5, recordedCalls: calls);

    final controller = ExoPlayerController(decodeMode: DecodeMode.software);
    addTearDown(controller.dispose);

    await controller.open('http://127.0.0.1:9000/stream.mp4');

    final open = calls.singleWhere((c) => c.method == 'open');
    expect((open.arguments as Map<Object?, Object?>)['decodeMode'], 'software');
  });

  testWidgets(
    'set_decode_mode_reconfigures_decoder_and_hides_stale_frame',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      installChannelMocks(returnedTextureId: 12, recordedCalls: calls);

      final controller = ExoPlayerController();
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        await controller.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 1280,
            height: 720,
            child: Builder(builder: controller.buildVideoSurface),
          ),
        ),
      );

      await controller.open('http://127.0.0.1:9000/ep1.mp4');
      await tester.pump();
      await emitPlatformEvent(<String, Object?>{
        'state': 'playing',
        'positionMs': 500,
        'durationMs': 60000,
        'bufferedMs': 5000,
        'width': 1920,
        'height': 1080,
        'pixelRatio': 1.0,
        'textureId': 12,
        'hasFirstFrame': true,
      });
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);

      await controller.setDecodeMode(DecodeMode.software);
      await tester.pump();

      final call = calls.singleWhere((c) => c.method == 'setDecodeMode');
      expect(call.arguments, <String, Object?>{
        'mode': 'software',
        'reopen': true,
      });
      // The decoder is rebuilt natively: the old frame is stale until the new
      // decoder renders, so the Texture must be hidden again.
      expect(find.byType(Texture), findsNothing);

      await controller.setDecodeMode(DecodeMode.hardware, reopen: false);
      await tester.pump();

      final setDecodeCalls =
          calls.where((c) => c.method == 'setDecodeMode').toList();
      expect(setDecodeCalls, hasLength(2));
      expect(setDecodeCalls.last.arguments, <String, Object?>{
        'mode': 'hardware',
        'reopen': false,
      });
    },
  );
}
