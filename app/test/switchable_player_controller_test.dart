// SPDX-License-Identifier: GPL-3.0-only
// SwitchablePlayerController: stable identity, ordered hot-swaps, replay.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:redfruit_tv/core/player/exo_player_controller.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/mpv_player_controller.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/core/player/switchable_player_controller.dart';

class _FakeMpvPlatformPlayer extends PlatformPlayer {
  _FakeMpvPlatformPlayer() : super(configuration: const PlayerConfiguration());

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    durationController.add(const Duration(minutes: 1));
  }

  @override
  Future<void> play() async {
    state = state.copyWith(playing: true);
    playingController.add(true);
  }

  @override
  Future<void> pause() async {
    state = state.copyWith(playing: false);
    playingController.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    positionController.add(position);
  }

  @override
  Future<void> setRate(double rate) async {
    rateController.add(rate);
  }
}

/// Fake backend that records cross-controller ordering in a shared log.
class _LoggingPlayerController extends FakePlayerController {
  _LoggingPlayerController(this.tag, this.log);

  final String tag;
  final List<String> log;

  @override
  Future<void> open(
    String url, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) {
    log.add('$tag.open');
    return super.open(url, startAt: startAt, autoPlay: autoPlay);
  }

  @override
  Future<void> dispose() {
    log.add('$tag.dispose');
    disposeCount += 1;
    // Deliberately skips FakePlayerController.dispose(): closing a broadcast
    // StreamController after a subscription was cancelled never completes
    // inside testWidgets' FakeAsync zone. SynchronousFuture keeps configure's
    // internal `await old.dispose()` from suspending on a microtask that the
    // FakeAsync zone would not drain.
    return SynchronousFuture<void>(null);
  }
}

typedef _Fixture = ({
  SwitchablePlayerController controller,
  List<FakePlayerController> created,
  List<String> log,
});

_Fixture _build() {
  final created = <FakePlayerController>[];
  final log = <String>[];
  var counter = 0;
  final controller = SwitchablePlayerController(
    initialBackend: PlayerBackend.exo,
    initialDecodeMode: DecodeMode.auto,
    factory: (PlayerBackend backend, DecodeMode decodeMode) {
      final player = _LoggingPlayerController(
        '${backend.name}#${++counter}',
        log,
      );
      created.add(player);
      return player;
    },
  );
  return (controller: controller, created: created, log: log);
}

/// Lets broadcast-stream deliveries (which run in microtasks) land.
Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('creation is lazy and every transport call reaches the delegate', () async {
    final h = _build();
    addTearDown(h.controller.dispose);
    final received = <PlayerSnapshot>[];
    final sub = h.controller.snapshots.listen(received.add);
    addTearDown(sub.cancel);

    expect(h.created, isEmpty);

    await h.controller.open('http://127.0.0.1:9000/stream/1');
    expect(h.created, hasLength(1));
    final player = h.created.single;
    expect(player.opens.single.url, 'http://127.0.0.1:9000/stream/1');
    expect(player.opens.single.startAt, Duration.zero);
    expect(player.opens.single.autoPlay, isTrue);

    await h.controller.play();
    await h.controller.pause();
    await h.controller.seek(const Duration(seconds: 3));
    await h.controller.setSpeed(1.5);
    await h.controller.setRotationDegrees(90);
    await h.controller.setAspectMode(AspectMode.zoom);

    expect(player.pauseCount, 1);
    expect(player.seeks, <Duration>[const Duration(seconds: 3)]);
    expect(player.speeds, <double>[1.5]);
    // open() applies the tracked defaults, then the explicit calls land.
    expect(player.rotations, <int>[0, 90]);
    expect(player.aspectModes, <AspectMode>[AspectMode.fit, AspectMode.zoom]);

    player.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 9),
      ),
    );
    await _flush();
    expect(h.controller.current.position, const Duration(seconds: 9));
    expect(received.last.position, const Duration(seconds: 9));
  });

  test('exo -> mpv -> exo during playback disposes before opening', () async {
    final h = _build();
    addTearDown(h.controller.dispose);

    await h.controller.open('http://127.0.0.1:9000/stream/1');
    final exo1 = h.created.single as _LoggingPlayerController;
    exo1.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 42),
        duration: Duration(minutes: 10),
      ),
    );
    await _flush();
    await h.controller.setSpeed(1.5);
    await h.controller.setRotationDegrees(90);
    await h.controller.setAspectMode(AspectMode.zoom);

    await h.controller.configure(
      backend: PlayerBackend.mpv,
      decodeMode: DecodeMode.hardware,
    );

    expect(h.controller.activeBackend, PlayerBackend.mpv);
    expect(h.controller.decodeMode, DecodeMode.hardware);
    final mpv = h.created[1] as _LoggingPlayerController;
    expect(exo1.disposeCount, 1);
    expect(
      h.log.indexOf('exo#1.dispose'),
      lessThan(h.log.indexOf('mpv#2.open')),
      reason: 'the outgoing hardware decoder must be fully released first',
    );
    expect(mpv.opens.single.url, 'http://127.0.0.1:9000/stream/1');
    expect(mpv.opens.single.startAt, const Duration(seconds: 42));
    expect(mpv.opens.single.autoPlay, isTrue);
    expect(mpv.speeds, contains(1.5));
    expect(mpv.rotations, contains(90));
    expect(mpv.aspectModes, contains(AspectMode.zoom));

    await h.controller.configure(
      backend: PlayerBackend.exo,
      decodeMode: DecodeMode.auto,
    );

    final exo2 = h.created[2] as _LoggingPlayerController;
    expect(mpv.disposeCount, 1);
    expect(
      h.log.indexOf('mpv#2.dispose'),
      lessThan(h.log.indexOf('exo#3.open')),
    );
    expect(exo2.opens.single.url, 'http://127.0.0.1:9000/stream/1');
    expect(exo2.opens.single.startAt, const Duration(seconds: 42));
    expect(exo2.opens.single.autoPlay, isTrue);
    expect(exo2.speeds, contains(1.5));
  });

  testWidgets('video surface follows the active delegate', (
    WidgetTester tester,
  ) async {
    // The facade serializes async chains that await stream futures. Create
    // and drive them in the real async zone: inside testWidgets' FakeAsync
    // zone a pending microtask can be stranded and the await never resumes.
    late _Fixture h;
    await tester.runAsync(() async {
      h = _build();
    });
    addTearDown(h.controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 100,
          height: 100,
          child: Builder(builder: h.controller.buildVideoSurface),
        ),
      ),
    );

    // No backend yet: an opaque black box instead of a stale surface.
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is ColoredBox && widget.color == const Color(0xFF000000),
      ),
      findsOneWidget,
    );

    await tester.runAsync(
      () => h.controller.open('http://127.0.0.1:9000/stream/1'),
    );
    await tester.pump();
    final exo = h.created.single;
    expect(find.byKey(ObjectKey(exo)), findsOneWidget);

    await tester.runAsync(
      () => h.controller.configure(
        backend: PlayerBackend.mpv,
        decodeMode: DecodeMode.auto,
      ),
    );
    await tester.pump();
    final mpv = h.created[1];
    expect(find.byKey(ObjectKey(exo)), findsNothing);
    expect(find.byKey(ObjectKey(mpv)), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => h.controller.dispose());
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('decode mode change reuses the delegate', () async {
    final h = _build();
    addTearDown(h.controller.dispose);

    await h.controller.open('http://127.0.0.1:9000/stream/1');
    final player = h.created.single;

    await h.controller.configure(
      backend: PlayerBackend.exo,
      decodeMode: DecodeMode.software,
    );

    expect(h.created, hasLength(1));
    expect(player.disposeCount, 0);
    expect(player.decodeModes, <DecodeMode>[DecodeMode.software]);
    expect(h.controller.decodeMode, DecodeMode.software);
  });

  test('backend switch while idle disposes the delegate without reopening',
      () async {
    final h = _build();
    addTearDown(h.controller.dispose);

    await h.controller.open('http://127.0.0.1:9000/stream/1');
    final player = h.created.single;
    player.emit(const PlayerSnapshot());
    await _flush();
    expect(h.controller.current.state, PlayerLifecycle.idle);

    await h.controller.configure(
      backend: PlayerBackend.mpv,
      decodeMode: DecodeMode.auto,
    );

    expect(h.created, hasLength(1), reason: 'no new backend while idle');
    expect(player.disposeCount, 1);
    expect(player.opens, hasLength(1), reason: 'never reopened');
    expect(h.controller.activeBackend, PlayerBackend.mpv);
  });

  test('rapid configure calls serialize without leaking delegates', () async {
    final h = _build();
    addTearDown(h.controller.dispose);

    await h.controller.open('http://127.0.0.1:9000/stream/1');
    h.created.single.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 5),
      ),
    );
    await _flush();

    await Future.wait(<Future<void>>[
      h.controller.configure(
        backend: PlayerBackend.mpv,
        decodeMode: DecodeMode.auto,
      ),
      h.controller.configure(
        backend: PlayerBackend.exo,
        decodeMode: DecodeMode.hardware,
      ),
      h.controller.configure(
        backend: PlayerBackend.mpv,
        decodeMode: DecodeMode.software,
      ),
    ]);

    expect(h.controller.activeBackend, PlayerBackend.mpv);
    expect(h.controller.decodeMode, DecodeMode.software);
    expect(h.created, hasLength(4));
    for (final player in h.created.take(3)) {
      expect(player.disposeCount, 1, reason: 'every outgoing delegate ends');
    }
    expect(h.created.last.disposeCount, 0);
  });

  test('factory error surfaces as an error instead of throwing', () async {
    final created = <FakePlayerController>[];
    final controller = SwitchablePlayerController(
      initialBackend: PlayerBackend.exo,
      initialDecodeMode: DecodeMode.auto,
      factory: (PlayerBackend backend, DecodeMode decodeMode) {
        if (backend == PlayerBackend.mpv) {
          throw StateError('libmpv missing');
        }
        final player = FakePlayerController();
        created.add(player);
        return player;
      },
    );
    addTearDown(controller.dispose);
    final states = <PlayerLifecycle>[];
    final sub = controller.snapshots.listen(
      (PlayerSnapshot snapshot) => states.add(snapshot.state),
    );
    addTearDown(sub.cancel);

    await controller.open('http://127.0.0.1:9000/stream/1');
    created.single.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.playing,
        position: Duration(seconds: 1),
      ),
    );
    await _flush();

    await controller.configure(
      backend: PlayerBackend.mpv,
      decodeMode: DecodeMode.auto,
    );

    expect(controller.current.state, PlayerLifecycle.error);
    expect(controller.current.errorMessage, contains('Failed to initialize mpv'));
    expect(created.single.disposeCount, 1);
    await _flush();
    expect(states, contains(PlayerLifecycle.error));
  });

  test('open replays pre-configured speed and speed across idle switch',
      () async {
    final h = _build();
    addTearDown(h.controller.dispose);

    await h.controller.setSpeed(1.75);
    await h.controller.open('http://127.0.0.1:9000/stream/1');
    final first = h.created.single;
    expect(first.speeds, <double>[1.75]);

    // Transition to idle, switch backend, then open again: _lastSpeed replays.
    first.emit(const PlayerSnapshot());
    await _flush();
    await h.controller.configure(
      backend: PlayerBackend.mpv,
      decodeMode: DecodeMode.auto,
    );
    expect(h.created, hasLength(1));

    await h.controller.open('http://127.0.0.1:9000/stream/2');
    expect(h.created, hasLength(2));
    expect(h.created.last.speeds, <double>[1.75]);
  });

  test('factory error during open emits PlayerLifecycle.error instead of throwing',
      () async {
    final controller = SwitchablePlayerController(
      initialBackend: PlayerBackend.mpv,
      initialDecodeMode: DecodeMode.auto,
      factory: (PlayerBackend backend, DecodeMode decodeMode) {
        throw StateError('libmpv missing');
      },
    );
    addTearDown(controller.dispose);
    final states = <PlayerLifecycle>[];
    final sub = controller.snapshots.listen(
      (PlayerSnapshot snapshot) => states.add(snapshot.state),
    );
    addTearDown(sub.cancel);

    await controller.open('http://127.0.0.1:9000/stream/1');

    expect(controller.current.state, PlayerLifecycle.error);
    expect(controller.current.errorMessage, contains('Failed to initialize mpv'));
    await _flush();
    expect(states, contains(PlayerLifecycle.error));
  });

  test('configure with reopenIfActive: false disposes without reopening stale url',
      () async {
    final h = _build();
    addTearDown(h.controller.dispose);

    await h.controller.open('http://127.0.0.1:9000/stream/1');
    final exo = h.created.single;
    exo.emit(
      const PlayerSnapshot(
        state: PlayerLifecycle.paused,
        position: Duration(seconds: 20),
      ),
    );
    await _flush();

    await h.controller.configure(
      backend: PlayerBackend.mpv,
      decodeMode: DecodeMode.software,
      reopenIfActive: false,
    );

    expect(h.created, hasLength(1), reason: 'must not open stale URL on switch');
    expect(exo.disposeCount, 1);
    expect(exo.opens, hasLength(1));
    expect(h.controller.activeBackend, PlayerBackend.mpv);
    expect(h.controller.decodeMode, DecodeMode.software);
  });

  testWidgets(
    'swapping real Exo and Mpv surfaces while mounted disposes ValueNotifiers safely',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const methodChannel = MethodChannel(ExoPlayerController.methodChannelName);
      const codec = StandardMethodCodec();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        if (call.method == 'open') return 42;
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
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(methodChannel, null);
        messenger.setMockMessageHandler(
          ExoPlayerController.eventChannelName,
          null,
        );
      });

      late SwitchablePlayerController controller;
      await tester.runAsync(() async {
        controller = SwitchablePlayerController(
          initialBackend: PlayerBackend.exo,
          initialDecodeMode: DecodeMode.auto,
          factory: (PlayerBackend backend, DecodeMode decodeMode) {
            if (backend == PlayerBackend.exo) {
              return ExoPlayerController(decodeMode: decodeMode);
            }
            return MpvPlayerController(
              player: Player(platformPlayer: _FakeMpvPlatformPlayer()),
              decodeMode: decodeMode,
            );
          },
        );
      });
      addTearDown(() => tester.runAsync(() => controller.dispose()));

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            height: 180,
            child: Builder(builder: controller.buildVideoSurface),
          ),
        ),
      );

      await tester.runAsync(
        () => controller.open('http://127.0.0.1:9000/stream/1'),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.runAsync(
        () => controller.configure(
          backend: PlayerBackend.mpv,
          decodeMode: DecodeMode.auto,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.runAsync(
        () => controller.configure(
          backend: PlayerBackend.exo,
          decodeMode: DecodeMode.software,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
