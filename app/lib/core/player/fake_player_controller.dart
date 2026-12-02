// SPDX-License-Identifier: GPL-3.0-only
// Deterministic PlayerController for widget tests and offline previews.

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'player_controller.dart';

/// Records every call and lets a test push snapshots by hand.
class FakePlayerController implements PlayerController {
  FakePlayerController({PlayerSnapshot initial = const PlayerSnapshot()})
      : _current = initial;

  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();

  PlayerSnapshot _current;

  /// Every `open` call, in order.
  final List<({String url, Duration startAt, bool autoPlay})> opens =
      <({String url, Duration startAt, bool autoPlay})>[];

  /// Every seek call, in order.
  final List<Duration> seeks = <Duration>[];

  final List<double> speeds = <double>[];
  final List<int> rotations = <int>[];
  final List<AspectMode> aspectModes = <AspectMode>[];
  int pauseCount = 0;
  int disposeCount = 0;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  @override
  PlayerSnapshot get current => _current;

  /// Pushes a snapshot to the UI, exactly like a real backend would.
  void emit(PlayerSnapshot snapshot) {
    _current = snapshot;
    if (!_snapshots.isClosed) _snapshots.add(snapshot);
  }

  @override
  Future<void> open(
    String url, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) async {
    opens.add((url: url, startAt: startAt, autoPlay: autoPlay));
    emit(
      _current.copyWith(
        state: autoPlay ? PlayerLifecycle.loading : PlayerLifecycle.paused,
        position: startAt,
        clearError: true,
      ),
    );
  }

  @override
  Future<void> play() async =>
      emit(_current.copyWith(state: PlayerLifecycle.playing));

  @override
  Future<void> pause() async {
    pauseCount += 1;
    emit(_current.copyWith(state: PlayerLifecycle.paused));
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    emit(_current.copyWith(position: position));
  }

  @override
  Future<void> setSpeed(double rate) async => speeds.add(rate);

  @override
  Future<void> setRotationDegrees(int degrees) async => rotations.add(degrees);

  @override
  Future<void> setAspectMode(AspectMode mode) async => aspectModes.add(mode);

  @override
  Widget buildVideoSurface(BuildContext context) => const SizedBox.expand(
        key: ValueKey<String>('fake-video-surface'),
      );

  @override
  Future<void> dispose() async {
    disposeCount += 1;
    await _snapshots.close();
  }
}
