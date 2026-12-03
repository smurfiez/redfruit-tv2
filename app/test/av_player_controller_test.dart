// SPDX-License-Identifier: GPL-3.0-only
// AvPlayerController channel contract, snapshot mapping and capability tests.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/player/av_player_controller.dart';
import 'package:redfruit_tv/core/player/exo_player_controller.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel methodChannel =
      MethodChannel(AvPlayerController.methodChannelName);
  const StandardMethodCodec codec = StandardMethodCodec();

  void installChannelMocks({List<MethodCall>? recordedCalls}) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(methodChannel, (MethodCall call) async {
      recordedCalls?.add(call);
      if (call.method == 'enterPip') return true;
      return null;
    });
    messenger.setMockMessageHandler(
      AvPlayerController.eventChannelName,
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
      AvPlayerController.eventChannelName,
      null,
    );
  }

  Future<void> emitPlatformEvent(Map<String, Object?> payload) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    await messenger.handlePlatformMessage(
      AvPlayerController.eventChannelName,
      codec.encodeSuccessEnvelope(payload),
      (_) {},
    );
  }

  tearDown(clearChannelMocks);

  testWidgets('open_sends_exact_arguments_and_emits_loading', (
    WidgetTester tester,
  ) async {
    final calls = <MethodCall>[];
    installChannelMocks(recordedCalls: calls);

    final controller = AvPlayerController();
    addTearDown(controller.dispose);
    final snapshots = <PlayerSnapshot>[];
    controller.snapshots.listen(snapshots.add);
    addTearDown(clearChannelMocks);

    await controller.open(
      'http://127.0.0.1:9000/stream/abc',
      startAt: const Duration(milliseconds: 4200),
      autoPlay: false,
    );
    await tester.pump();

    final open = calls.singleWhere((MethodCall call) => call.method == 'open');
    expect(open.arguments, <String, Object?>{
      'url': 'http://127.0.0.1:9000/stream/abc',
      'startAtMs': 4200,
      'autoPlay': false,
      'rotation': 0,
      'aspect': 'fit',
      'muted': false,
    });
    expect(controller.current.state, PlayerLifecycle.loading);
    expect(controller.current.position, const Duration(milliseconds: 4200));
    expect(snapshots.single.state, PlayerLifecycle.loading);
  });

  testWidgets('snapshot_events_map_every_field', (WidgetTester tester) async {
    installChannelMocks();
    final controller = AvPlayerController();
    addTearDown(controller.dispose);

    await controller.open('http://127.0.0.1:9000/ep1.mp4');
    await tester.pump();

    await emitPlatformEvent(<String, Object?>{
      'type': 'snapshot',
      'state': 'playing',
      'positionMs': 12340,
      'durationMs': 95000,
      'bufferedMs': 18000,
      'width': 1080,
      'height': 1920,
      'droppedFrames': 3,
      'decoder': 'VideoToolbox.HEVC',
      'message': null,
    });
    await tester.pump();

    expect(controller.current.state, PlayerLifecycle.playing);
    expect(controller.current.position, const Duration(milliseconds: 12340));
    expect(controller.current.duration, const Duration(milliseconds: 95000));
    expect(controller.current.buffered, const Duration(milliseconds: 18000));
    expect(controller.current.videoSize, const Size(1080, 1920));
    expect(controller.current.droppedFrames, 3);
    expect(controller.current.decoderName, 'VideoToolbox.HEVC');
    expect(controller.current.errorMessage, isNull);

    for (final MapEntry<String, PlayerLifecycle> expected in <String,
        PlayerLifecycle>{
      'loading': PlayerLifecycle.loading,
      'paused': PlayerLifecycle.paused,
      'buffering': PlayerLifecycle.buffering,
      'completed': PlayerLifecycle.completed,
      'error': PlayerLifecycle.error,
    }.entries) {
      await emitPlatformEvent(<String, Object?>{
        'state': expected.key,
        'positionMs': 1,
        'durationMs': 2,
        'bufferedMs': 3,
        'width': 1080,
        'height': 1920,
        'message': expected.key == 'error' ? 'AVFoundation: boom' : null,
      });
      await tester.pump();
      expect(controller.current.state, expected.value);
    }
    expect(controller.current.errorMessage, 'AVFoundation: boom');

    // A 0x0 size while preparing must not collapse the surface.
    await emitPlatformEvent(<String, Object?>{
      'state': 'buffering',
      'positionMs': 0,
      'durationMs': 0,
      'bufferedMs': 0,
      'width': 0,
      'height': 0,
    });
    await tester.pump();
    expect(controller.current.videoSize, const Size(1080, 1920));
  });

  testWidgets('remote_command_events_stream_in_order', (
    WidgetTester tester,
  ) async {
    installChannelMocks();
    final controller = AvPlayerController();
    addTearDown(controller.dispose);

    final commands = <PlayerRemoteCommand>[];
    controller.remoteCommands.listen(commands.add);

    await controller.open('http://127.0.0.1:9000/ep1.mp4');
    await tester.pump();

    for (final String raw in <String>[
      'play',
      'pause',
      'togglePlayPause',
      'nextEpisode',
      'previousEpisode',
    ]) {
      await emitPlatformEvent(<String, Object?>{
        'type': 'remoteCommand',
        'command': raw,
      });
    }
    // Unknown and PiP events are ignored rather than crashing the stream.
    await emitPlatformEvent(<String, Object?>{
      'type': 'remoteCommand',
      'command': 'skipForward',
    });
    await emitPlatformEvent(<String, Object?>{'type': 'pipState', 'active': true});
    await tester.pump();

    expect(commands, <PlayerRemoteCommand>[
      PlayerRemoteCommand.play,
      PlayerRemoteCommand.pause,
      PlayerRemoteCommand.togglePlayPause,
      PlayerRemoteCommand.nextEpisode,
      PlayerRemoteCommand.previousEpisode,
    ]);
  });

  testWidgets('commands_use_exact_method_channel_signatures', (
    WidgetTester tester,
  ) async {
    final calls = <MethodCall>[];
    installChannelMocks(recordedCalls: calls);

    final controller = AvPlayerController();
    addTearDown(controller.dispose);

    await controller.play();
    await controller.pause();
    await controller.seek(const Duration(seconds: 12));
    await controller.setSpeed(1.5);
    await controller.setRotationDegrees(90);
    await controller.setRotationDegrees(180);
    await controller.setRotationDegrees(270);
    await controller.setRotationDegrees(0);
    await controller.setAspectMode(AspectMode.zoom);
    await controller.setAspectMode(AspectMode.fill);
    await controller.setMuted(true);
    await controller.setAutoPip(true);
    await controller.enterPip();
    await controller.updateNowPlaying(
      title: 'Drama 1',
      subtitle: 'Ep 5 / 80',
      artworkLocalUrl: 'http://127.0.0.1:47821/img?u=abc',
      duration: const Duration(minutes: 30),
      position: const Duration(minutes: 2),
      rate: 1.25,
      playing: true,
      hasNext: true,
      hasPrev: false,
    );
    await controller.updateNowPlaying(
      title: 'Drama 1',
      subtitle: 'Ep 5 / 80',
      duration: const Duration(minutes: 30),
      position: const Duration(minutes: 2),
      rate: 1.25,
      playing: false,
      hasNext: false,
      hasPrev: true,
    );
    await controller.clearNowPlaying();
    await controller.dispose();
    addTearDown(clearChannelMocks);

    List<MethodCall> of(String method) =>
        calls.where((MethodCall call) => call.method == method).toList();

    expect(of('play'), hasLength(1));
    expect(of('pause'), hasLength(1));
    expect(of('seek').single.arguments, <String, Object?>{'positionMs': 12000});
    expect(of('setSpeed').single.arguments, <String, Object?>{'speed': 1.5});
    expect(
      of('setRotation').map((MethodCall call) => call.arguments),
      <Object?>[
        <String, Object?>{'degrees': 90},
        <String, Object?>{'degrees': 180},
        <String, Object?>{'degrees': 270},
        <String, Object?>{'degrees': 0},
      ],
    );
    expect(
      of('setAspect').map((MethodCall call) => call.arguments),
      <Object?>[
        <String, Object?>{'aspect': 'zoom'},
        <String, Object?>{'aspect': 'fill'},
      ],
    );
    expect(of('setMuted').single.arguments, <String, Object?>{'muted': true});
    expect(of('setAutoPip').single.arguments, <String, Object?>{'enabled': true});
    expect(of('enterPip'), hasLength(1));

    final List<MethodCall> nowPlaying = of('updateNowPlaying');
    expect(nowPlaying, hasLength(2));
    expect(nowPlaying.first.arguments, <String, Object?>{
      'title': 'Drama 1',
      'subtitle': 'Ep 5 / 80',
      'artworkLocalUrl': 'http://127.0.0.1:47821/img?u=abc',
      'durationMs': 1800000,
      'positionMs': 120000,
      'rate': 1.25,
      'playing': true,
      'hasNext': true,
      'hasPrev': false,
    });
    // A null artwork URL is omitted so Swift keeps the cached image.
    expect(
      (nowPlaying.last.arguments! as Map<Object?, Object?>)
          .containsKey('artworkLocalUrl'),
      isFalse,
    );

    expect(of('clearNowPlaying'), hasLength(1));
    expect(of('release'), hasLength(1));
  });

  testWidgets('set_rotation_rejects_illegal_degrees', (
    WidgetTester tester,
  ) async {
    final calls = <MethodCall>[];
    installChannelMocks(recordedCalls: calls);
    final controller = AvPlayerController();
    addTearDown(controller.dispose);

    await expectLater(
      controller.setRotationDegrees(45),
      throwsArgumentError,
    );
    expect(calls.where((MethodCall call) => call.method == 'setRotation'), isEmpty);
  });

  testWidgets('non_ios_surface_is_a_plain_black_box_without_pip', (
    WidgetTester tester,
  ) async {
    installChannelMocks();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final controller = AvPlayerController();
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

    expect(find.byType(UiKitView), findsNothing);
    expect(controller.supportsPip, isFalse);
    final box = tester.widget<ColoredBox>(find.byType(ColoredBox));
    expect(box.color, const Color(0xFF000000));
  });

  testWidgets('ios_surface_is_a_non_interactive_platform_view', (
    WidgetTester tester,
  ) async {
    installChannelMocks();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final controller = AvPlayerController();
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await controller.dispose();
    });

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 390,
          height: 844,
          child: Builder(builder: controller.buildVideoSurface),
        ),
      ),
    );

    expect(controller.supportsPip, isTrue);
    expect(find.byType(IgnorePointer), findsOneWidget);
    final view = tester.widget<UiKitView>(find.byType(UiKitView));
    expect(view.viewType, AvPlayerController.viewType);
    expect(
      tester
          .widget<IgnorePointer>(find.byType(IgnorePointer))
          .ignoring,
      isTrue,
    );
  });

  testWidgets('factory_returns_avplayer_on_ios_and_keeps_tv_backends', (
    WidgetTester tester,
  ) async {
    installChannelMocks();
    // The TV backend's own channel must answer `release` too.
    const MethodChannel exoChannel =
        MethodChannel('com.redfruit.tv2/exo_player');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(exoChannel, (MethodCall call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(exoChannel, null));

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final ios = createPlayerController();
    expect(ios, isA<AvPlayerController>());
    await ios.dispose();
    debugDefaultTargetPlatformOverride = null;

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final android = createPlayerController();
    expect(android, isA<ExoPlayerController>());
    await android.dispose();
    debugDefaultTargetPlatformOverride = null;
  });
}
