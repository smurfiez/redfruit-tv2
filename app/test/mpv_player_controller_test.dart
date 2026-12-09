// SPDX-License-Identifier: GPL-3.0-only
// MpvPlayerController: hwdec mapping, independent video-size tracking,
// reactive surface state, startAt restoration, decode-mode re-open & disposal.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:redfruit_tv/core/player/mpv_player_controller.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';

/// Minimal [PlatformPlayer] stub backed by the real broadcast streams of the
/// base class: no native libmpv, no platform channels, fully controllable.
class _FakePlatformPlayer extends PlatformPlayer {
  _FakePlatformPlayer() : super(configuration: const PlayerConfiguration());

  final List<String> opened = <String>[];
  final List<Duration> seeks = <Duration>[];
  final List<double> rates = <double>[];
  int playCount = 0;
  int pauseCount = 0;
  bool disposed = false;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opened.add(playable is Media ? playable.uri : playable.toString());
    // libmpv reports the stream duration as soon as demuxing starts.
    durationController.add(const Duration(minutes: 1));
  }

  @override
  Future<void> play() async {
    playCount += 1;
    state = state.copyWith(playing: true);
    playingController.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCount += 1;
    state = state.copyWith(playing: false);
    playingController.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    positionController.add(position);
  }

  @override
  Future<void> setRate(double rate) async {
    rates.add(rate);
    rateController.add(rate);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await super.dispose();
  }

  void emitWidth(int? width) => widthController.add(width);
  void emitHeight(int? height) => heightController.add(height);
  void emitPosition(Duration position) => positionController.add(position);
  void emitPlaying(bool playing) {
    state = state.copyWith(playing: playing);
    playingController.add(playing);
  }
  void emitBuffering(bool buffering) => bufferingController.add(buffering);
  void emitCompleted(bool completed) => completedController.add(completed);
  void emitError(String message) => errorController.add(message);
}

MpvPlayerController _createController(_FakePlatformPlayer fake) {
  return MpvPlayerController(player: Player(platformPlayer: fake));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('hwdecFor', () {
    test('maps every decode mode onto the mpv hwdec property', () {
      expect(MpvPlayerController.hwdecFor(DecodeMode.auto), 'auto-safe');
      expect(
        MpvPlayerController.hwdecFor(DecodeMode.hardware),
        'mediacodec,mediacodec-copy',
      );
      expect(MpvPlayerController.hwdecFor(DecodeMode.software), 'no');
    });
  });

  group('decoderLabel', () {
    test('marks hardware decoders and falls back to lavc for software', () {
      expect(
        MpvPlayerController.decoderLabel('mediacodec', 'hevc'),
        'mediacodec (hevc) (HW)',
      );
      expect(
        MpvPlayerController.decoderLabel('no', 'h264'),
        'lavc (h264) (SW)',
      );
      expect(
        MpvPlayerController.decoderLabel('', ''),
        'lavc (unknown) (SW)',
      );
    });
  });

  group('video size tracking', () {
    test('width arriving before height updates videoSize', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      fake.emitWidth(720);
      await pumpEventQueue();
      expect(
        controller.current.videoSize,
        Size.zero,
        reason: 'a lone width must not fabricate a size',
      );
      expect(controller.debugHasFirstFrame, isFalse);

      fake.emitHeight(1280);
      await pumpEventQueue();
      expect(controller.current.videoSize, const Size(720, 1280));
      expect(controller.debugHasFirstFrame, isTrue);
    });

    test('height arriving before width updates videoSize', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      fake.emitHeight(1920);
      await pumpEventQueue();
      expect(controller.current.videoSize, Size.zero);

      fake.emitWidth(1080);
      await pumpEventQueue();
      expect(controller.current.videoSize, const Size(1080, 1920));
      expect(controller.debugHasFirstFrame, isTrue);
    });
  });

  group('surface state', () {
    testWidgets('buildVideoSurface starts as an opaque black placeholder', (
      WidgetTester tester,
    ) async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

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

      final box = tester.widget<ColoredBox>(find.byType(ColoredBox));
      expect(box.color, const Color(0xFF000000));
      expect(
        find.byWidgetPredicate(
          (Widget widget) => widget is ValueListenableBuilder,
        ),
        findsOneWidget,
      );
    });

    testWidgets('rotation and aspect update the surface notifier reactively', (
      WidgetTester tester,
    ) async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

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

      final builder = tester.widget<ValueListenableBuilder<Object?>>(
        find.byWidgetPredicate(
          (Widget widget) => widget is ValueListenableBuilder,
        ),
      );
      expect(
        builder.valueListenable,
        same(controller.debugSurfaceListenable),
      );

      var notifications = 0;
      void listener() => notifications += 1;
      builder.valueListenable.addListener(listener);
      addTearDown(() => builder.valueListenable.removeListener(listener));

      await controller.setRotationDegrees(90);
      expect(controller.debugRotationDegrees, 90);
      expect(notifications, 1, reason: 'the notifier drives the rebuild');
      await tester.pump();

      await controller.setAspectMode(AspectMode.zoom);
      expect(controller.debugAspectMode, AspectMode.zoom);
      expect(notifications, 2);
      await tester.pump();

      expect(
        () => controller.setRotationDegrees(45),
        throwsArgumentError,
      );
    });
  });

  group('open', () {
    test('resets hasFirstFrame and restores startAt / autoPlay', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      fake.emitWidth(1920);
      fake.emitHeight(1080);
      await pumpEventQueue();
      expect(controller.debugHasFirstFrame, isTrue);

      await controller.open(
        'https://cdn.test/ep1.mp4',
        startAt: const Duration(seconds: 42),
        autoPlay: false,
      );
      expect(controller.current.state, PlayerLifecycle.paused);
      expect(controller.debugHasFirstFrame, isFalse);
      expect(controller.current.videoSize, Size.zero);
      expect(controller.current.position, const Duration(seconds: 42));
      expect(fake.opened, <String>['https://cdn.test/ep1.mp4']);
      expect(fake.seeks, contains(const Duration(seconds: 42)));
      expect(fake.playCount, 0);

      await controller.open('https://cdn.test/ep2.mp4');
      expect(fake.opened, hasLength(2));
      expect(fake.playCount, 1);
    });

    test('re-applies the last speed after a re-open', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      await controller.setSpeed(1.5);
      await controller.open('https://cdn.test/ep1.mp4');
      expect(fake.rates.last, 1.5);
    });
  });

  group('setDecodeMode', () {
    test('re-opens the current stream at the current position when active',
        () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      await controller.open('https://cdn.test/ep1.mp4');
      expect(fake.opened, hasLength(1));

      fake.emitPlaying(true);
      fake.emitPosition(const Duration(seconds: 30));
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.playing);

      await controller.setDecodeMode(DecodeMode.hardware);
      expect(fake.opened, hasLength(2));
      expect(fake.opened.last, 'https://cdn.test/ep1.mp4');
      expect(fake.seeks.last, const Duration(seconds: 30));
      expect(fake.playCount, 2, reason: 'original open + re-open while playing');

      // Selecting the same mode is a no-op.
      await controller.setDecodeMode(DecodeMode.hardware);
      expect(fake.opened, hasLength(2));
    });

    test('re-opens paused when active and currently paused', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      await controller.open(
        'https://cdn.test/ep1.mp4',
        startAt: const Duration(seconds: 42),
        autoPlay: false,
      );
      expect(controller.current.state, PlayerLifecycle.paused);
      expect(fake.playCount, 0);

      await controller.setDecodeMode(DecodeMode.software);
      expect(fake.opened, hasLength(2));
      expect(controller.current.state, PlayerLifecycle.paused);
      expect(fake.playCount, 0, reason: 'must remain paused across re-open');
    });

    test('does not re-open when nothing is active', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      await controller.setDecodeMode(DecodeMode.software);
      expect(fake.opened, isEmpty);
    });
  });

  group('error and lifecycle', () {
    test('stream errors surface as PlayerLifecycle.error', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      fake.emitError('decoder exploded');
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.error);
      expect(controller.current.errorMessage, 'decoder exploded');
    });

    test('buffering(false) resumes playing when playing, paused when paused',
        () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      await controller.open('https://cdn.test/ep1.mp4');
      fake.emitPlaying(true);
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.playing);

      fake.emitBuffering(true);
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.buffering);

      fake.emitBuffering(false);
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.playing);

      await controller.pause();
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.paused);

      fake.emitBuffering(true);
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.buffering);

      fake.emitBuffering(false);
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.paused);
    });

    test('buffering keeps a loaded item out of the loading state', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      addTearDown(controller.dispose);

      await controller.open('https://cdn.test/ep1.mp4');
      fake.emitBuffering(true);
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.buffering);

      fake.emitCompleted(true);
      await pumpEventQueue();
      expect(controller.current.state, PlayerLifecycle.completed);
    });
  });

  group('dispose', () {
    test('cancels subscriptions, closes streams and is idempotent', () async {
      final fake = _FakePlatformPlayer();
      final controller = _createController(fake);
      await controller.open(
        'https://cdn.test/ep1.mp4',
        startAt: const Duration(seconds: 10),
      );
      fake.emitPlaying(true);
      await pumpEventQueue();

      await controller.dispose();
      expect(fake.disposed, isTrue);
      expect(await controller.snapshots.toList(), isEmpty);

      // The native streams are closed, so the fake can no longer feed the
      // controller (its subscriptions are gone with the player).
      expect(() => fake.emitWidth(100), throwsStateError);

      await controller.dispose();
    });
  });
}
