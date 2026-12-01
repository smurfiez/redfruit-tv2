// SPDX-License-Identifier: GPL-3.0-only
// Hardware codec / platform probe. The Kotlin side answers on
// `com.redfruit.tv2/codec_probe` (see ExoPlayerPlugin.kt); tests use the fake.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the device reports about its decode and platform capabilities.
@immutable
class CodecProbeResult {
  const CodecProbeResult({
    this.available = false,
    this.supportsHevc = false,
    this.supportsAvc = false,
    this.maxHeight = 1080,
    this.decoders = const <String>[],
    this.apiLevel = 0,
    this.abi = '',
    this.abis = const <String>[],
    this.playerBackend = 'exo',
  });

  /// `false` when the platform channel is missing (desktop, widget tests).
  final bool available;
  final bool supportsHevc;
  final bool supportsAvc;

  /// Tallest width the hardware decoder advertises, capped at 1080.
  final int maxHeight;
  final List<String> decoders;
  final int apiLevel;

  /// Primary ABI, e.g. `armeabi-v7a`.
  final String abi;
  final List<String> abis;

  /// `exo` or `mpv`.
  final String playerBackend;

  static const CodecProbeResult unavailable = CodecProbeResult();

  @override
  String toString() =>
      'CodecProbeResult(available: $available, hevc: $supportsHevc, '
      'maxHeight: $maxHeight, api: $apiLevel, abi: $abi, '
      'backend: $playerBackend)';
}

/// Seam so widget tests never touch a platform channel.
abstract class CodecProbe {
  Future<CodecProbeResult> probe();
}

/// Production probe over the Kotlin `codec_probe` channel.
class MethodChannelCodecProbe implements CodecProbe {
  const MethodChannelCodecProbe();

  static const MethodChannel channel = MethodChannel(
    'com.redfruit.tv2/codec_probe',
  );

  @override
  Future<CodecProbeResult> probe() async {
    try {
      final raw = await channel.invokeMapMethod<String, Object?>('probe');
      if (raw == null) return CodecProbeResult.unavailable;
      List<String> strings(Object? value) => (value as List<Object?>? ?? const [])
          .map((item) => item.toString())
          .toList(growable: false);
      return CodecProbeResult(
        available: true,
        supportsHevc: raw['supportsHevc'] == true,
        supportsAvc: raw['supportsAvc'] == true,
        maxHeight: (raw['maxHeight'] as num?)?.toInt() ?? 1080,
        decoders: strings(raw['decoders']),
        apiLevel: (raw['apiLevel'] as num?)?.toInt() ?? 0,
        abi: (raw['abi'] as String?) ?? '',
        abis: strings(raw['abis']),
        playerBackend: (raw['playerBackend'] as String?) ?? 'exo',
      );
    } on MissingPluginException {
      return CodecProbeResult.unavailable;
    } on PlatformException {
      return CodecProbeResult.unavailable;
    }
  }
}

/// Deterministic probe for widget tests and previews.
class FakeCodecProbe implements CodecProbe {
  FakeCodecProbe({
    this.result = const CodecProbeResult(
      available: true,
      supportsHevc: true,
      supportsAvc: true,
      maxHeight: 1080,
      decoders: <String>['OMX.MTK.VIDEO.DECODER.HEVC'],
      apiLevel: 24,
      abi: 'armeabi-v7a',
      abis: <String>['armeabi-v7a', 'armeabi'],
    ),
  });

  CodecProbeResult result;
  int probeCount = 0;

  @override
  Future<CodecProbeResult> probe() async {
    probeCount += 1;
    return result;
  }
}

final codecProbeProvider = Provider<CodecProbe>(
  (ref) => const MethodChannelCodecProbe(),
);
