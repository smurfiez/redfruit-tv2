// SPDX-License-Identifier: GPL-3.0-only
// A stable PlayerController facade that hot-swaps the exo / mpv backend.

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'player_controller.dart';

/// Builds one backend instance for [backend] and [decodeMode].
typedef PlayerBackendFactory =
    PlayerController Function(PlayerBackend backend, DecodeMode decodeMode);

/// Keeps ONE [PlayerController] identity while the Android backend underneath
/// changes between Media3 ExoPlayer and libmpv.
///
/// `HomeController`, the player screens and `videoPlayingProvider` capture a
/// single controller for their whole lifetime, so swapping by invalidating the
/// provider would dispose a controller a live `PlayerViewModel` still uses.
/// This facade owns a broadcast [snapshots] stream, a [buildVideoSurface] that
/// follows the active delegate, and replays the last open/speed/rotation/aspect
/// intent onto the incoming backend.
///
/// Every switch is serialized and disposes the outgoing backend before the
/// incoming one is created: some Android 7 SoCs allow only one active hardware
/// MediaCodec, so two overlapping instances would fail to start.
class SwitchablePlayerController implements PlayerController {
  SwitchablePlayerController({
    required PlayerBackend initialBackend,
    required DecodeMode initialDecodeMode,
    required PlayerBackendFactory factory,
  }) : _backend = initialBackend,
       _decodeMode = initialDecodeMode,
       // The public parameter is `factory`; the field stays private.
       // ignore: prefer_initializing_formals
       _factory = factory;

  PlayerBackend _backend;
  DecodeMode _decodeMode;
  final PlayerBackendFactory _factory;

  PlayerController? _delegate;
  final ValueNotifier<PlayerController?> _delegateNotifier =
      ValueNotifier<PlayerController?>(null);
  StreamSubscription<PlayerSnapshot>? _delegateSub;

  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _current = const PlayerSnapshot();

  // Replayed onto the incoming backend when it replaces the outgoing one.
  String? _lastUrl;
  double _lastSpeed = 1.0;
  int _lastRotation = 0;
  AspectMode _lastAspect = AspectMode.fit;

  bool _disposed = false;
  Future<void>? _disposeOp;

  /// Serializes [configure] / [open] / [dispose] so an exo->mpv switch can
  /// never interleave with a concurrent open or a second configure.
  Future<void> _opChain = Future<void>.value();

  /// The backend the facade currently points at.
  PlayerBackend get activeBackend => _backend;

  /// The decoder path the facade currently points at.
  DecodeMode get decodeMode => _decodeMode;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  @override
  PlayerSnapshot get current => _current;

  Future<T> _serialized<T>(Future<T> Function() fn) {
    final Future<T> result = _opChain.then((_) => fn());
    // Keep the chain alive after an error while still surfacing it to the
    // caller: the next queued operation must run regardless.
    _opChain = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _emit(PlayerSnapshot snapshot) {
    _current = snapshot;
    if (!_snapshots.isClosed) _snapshots.add(snapshot);
  }

  void _onDelegateSnapshot(PlayerSnapshot snapshot) => _emit(snapshot);

  PlayerController _ensureDelegate() {
    final existing = _delegate;
    if (existing != null) return existing;
    final delegate = _factory(_backend, _decodeMode);
    _delegate = delegate;
    _delegateSub = delegate.snapshots.listen(_onDelegateSnapshot);
    _delegateNotifier.value = delegate;
    return delegate;
  }

  /// Switches the backend and/or decoder path, resuming the current stream on
  /// the incoming backend when one was active.
  Future<void> configure({
    required PlayerBackend backend,
    required DecodeMode decodeMode,
    bool reopenIfActive = true,
  }) {
    return _serialized(() async {
      if (_disposed) return;
      if (backend == _backend && decodeMode == _decodeMode) return;

      if (backend == _backend) {
        // Case A: same backend, only the decoder path changes. The surface and
        // the native player stay alive; the backend reconfigures in place.
        _decodeMode = decodeMode;
        final delegate = _delegate;
        if (delegate != null) {
          await delegate.setDecodeMode(decodeMode, reopen: reopenIfActive);
        }
        return;
      }

      // Case B: exo <-> mpv. Capture what the user is watching first.
      final bool wasActive =
          _current.isActive || _current.state == PlayerLifecycle.loading;
      final bool wasPlaying =
          _current.state == PlayerLifecycle.playing ||
          _current.state == PlayerLifecycle.buffering ||
          _current.state == PlayerLifecycle.loading;
      final Duration resumePos = _current.position;
      final String? url = _lastUrl;

      _backend = backend;
      _decodeMode = decodeMode;
      if (wasActive) {
        // Loading, not idle: PlayerViewModel must not read the swap as a
        // completion or an error.
        _emit(
          _current.copyWith(state: PlayerLifecycle.loading, clearError: true),
        );
      }

      // Dispose-before-create. Cancelling the subscription first also keeps
      // late snapshots from the dying backend out of the facade stream.
      await _delegateSub?.cancel();
      _delegateSub = null;
      final old = _delegate;
      _delegate = null;
      // The surface builder must let go of the outgoing delegate before its
      // Texture/Video (and its internal ValueNotifier) is disposed underneath
      // a still-mounted frame.
      _delegateNotifier.value = null;
      if (old != null) await old.dispose();

      if (!reopenIfActive || !wasActive || url == null) {
        // Nothing on screen, or the caller will re-open a newly negotiated
        // stream: leave the new backend uncreated until the next open().
        _delegateNotifier.value = null;
        return;
      }

      // Create and resume on the incoming backend.
      PlayerController next;
      try {
        next = _factory(backend, decodeMode);
      } catch (error) {
        _emit(
          _current.copyWith(
            state: PlayerLifecycle.error,
            errorMessage: 'Failed to initialize ${backend.name}: $error',
          ),
        );
        return;
      }
      _delegate = next;
      _delegateSub = next.snapshots.listen(_onDelegateSnapshot);
      _delegateNotifier.value = next;
      await next.setRotationDegrees(_lastRotation);
      await next.setAspectMode(_lastAspect);
      await next.open(url, startAt: resumePos, autoPlay: wasPlaying);
      if ((_lastSpeed - 1.0).abs() > 0.001) {
        await next.setSpeed(_lastSpeed);
      }
    });
  }

  @override
  Future<void> open(
    String url, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) {
    return _serialized(() async {
      if (_disposed) return;
      _lastUrl = url;
      final PlayerController delegate;
      try {
        delegate = _ensureDelegate();
      } catch (error) {
        _emit(
          _current.copyWith(
            state: PlayerLifecycle.error,
            errorMessage: 'Failed to initialize ${_backend.name}: $error',
          ),
        );
        return;
      }
      await delegate.setRotationDegrees(_lastRotation);
      await delegate.setAspectMode(_lastAspect);
      await delegate.open(url, startAt: startAt, autoPlay: autoPlay);
      if ((_lastSpeed - 1.0).abs() > 0.001) {
        await delegate.setSpeed(_lastSpeed);
      }
    });
  }

  @override
  Future<void> play() async {
    await _delegate?.play();
  }

  @override
  Future<void> pause() async {
    await _delegate?.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    await _delegate?.seek(position);
  }

  @override
  Future<void> setSpeed(double rate) async {
    _lastSpeed = rate;
    await _delegate?.setSpeed(rate);
  }

  @override
  Future<void> setRotationDegrees(int degrees) async {
    _lastRotation = degrees;
    await _delegate?.setRotationDegrees(degrees);
  }

  @override
  Future<void> setAspectMode(AspectMode mode) async {
    _lastAspect = mode;
    await _delegate?.setAspectMode(mode);
  }

  @override
  Future<void> setDecodeMode(DecodeMode mode, {bool reopen = true}) {
    return _serialized(() async {
      if (_disposed) return;
      _decodeMode = mode;
      await _delegate?.setDecodeMode(mode, reopen: reopen);
    });
  }

  @override
  Widget buildVideoSurface(BuildContext context) {
    return ValueListenableBuilder<PlayerController?>(
      valueListenable: _delegateNotifier,
      builder: (BuildContext context, PlayerController? delegate, _) {
        if (delegate == null) {
          return const ColoredBox(
            color: Color(0xFF000000),
            child: SizedBox.expand(),
          );
        }
        // ObjectKey forces Flutter to unmount the outgoing backend's Texture
        // and mount the incoming backend's Video (and vice versa).
        return KeyedSubtree(
          key: ObjectKey(delegate),
          child: delegate.buildVideoSurface(context),
        );
      },
    );
  }

  @override
  Future<void> dispose() {
    final existing = _disposeOp;
    if (existing != null) return existing;
    _disposed = true;
    final op = _serialized(() async {
      await _delegateSub?.cancel();
      _delegateSub = null;
      final delegate = _delegate;
      _delegate = null;
      if (delegate != null) await delegate.dispose();
      if (!_snapshots.isClosed) await _snapshots.close();
      _delegateNotifier.dispose();
    });
    _disposeOp = op;
    return op;
  }
}
