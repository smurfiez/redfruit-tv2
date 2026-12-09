// SPDX-License-Identifier: GPL-3.0-only
// Diagnostics + storage panes and the grouped settings primitives they share.

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/codec_probe.dart';
import '../../core/cover_image_cache.dart';
import '../../core/frame_stats.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../data/settings_store.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';

/// Grouped card that hosts settings rows.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.child, this.title});

  final Widget child;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return LiquidGlassSurface(
      borderRadius: const BorderRadius.all(Radius.circular(24)),
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (title != null) ...<Widget>[
            Text(
              title!,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: tokens.labelSecondary,
                letterSpacing: 0.4,
              ),
            ),
            const SizedBox(height: 12),
          ],
          child,
        ],
      ),
    );
  }
}

/// One `label → value` line inside a [SettingsCard].
class SettingsInfoRow extends StatelessWidget {
  const SettingsInfoRow({
    super.key,
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            flex: 4,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: tokens.labelSecondary,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            flex: 6,
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Focusable, rim-lit action button shared by every settings pane.
class SettingsActionButton extends StatefulWidget {
  const SettingsActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final bool autofocus;

  @override
  State<SettingsActionButton> createState() => _SettingsActionButtonState();
}

class _SettingsActionButtonState extends State<SettingsActionButton> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onPressed();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration:
              disableAnimations ? Duration.zero : const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          decoration: BoxDecoration(
            color: tokens.bgElevated,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (widget.icon != null) ...<Widget>[
                Icon(widget.icon, size: 18, color: tokens.labelPrimary),
                const SizedBox(width: 8),
              ],
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: RedfruitTokens.tvLabelLarge,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Settings → Storage & Cache: image cache size and the clear action.
class ImageCachePane extends ConsumerStatefulWidget {
  const ImageCachePane({super.key});

  @override
  ConsumerState<ImageCachePane> createState() => _ImageCachePaneState();
}

class _ImageCachePaneState extends ConsumerState<ImageCachePane> {
  int? _cacheBytes;
  int? _coverCacheBytes;
  bool _failed = false;
  List<String> _preloadEvents = const <String>[];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    int? bytes;
    int? coverBytes;
    List<String> events = const <String>[];
    try {
      final DiagnosticsDto snapshot =
          await ref.read(bridgeProvider).diagnosticsSnapshot();
      bytes = snapshot.cacheBytes;
      coverBytes = snapshot.coverCacheBytes;
      events = snapshot.preloadEvents;
    } catch (_) {
      bytes = null;
    }
    if (!mounted) return;
    setState(() {
      _cacheBytes = bytes;
      _coverCacheBytes = coverBytes;
      _failed = bytes == null;
      _preloadEvents = events;
    });
  }

  Future<void> _clear() async {
    try {
      await ref.read(bridgeProvider).clearImageCache();
      // Drop Flutter's in-memory decoded image cache too, so removed
      // posters do not survive in RAM after the disk cache is cleared.
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _cacheBytes = 0;
      // The persistent cover cache is intentionally left untouched.
      _failed = false;
    });
  }

  Future<void> _clearCover() async {
    final Bridge bridge = ref.read(bridgeProvider);
    try {
      await bridge.clearCoverCache();
      CoverImageCache.clear(bridge);
      // Drop decoded covers so a cleared disk cache cannot survive in RAM.
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _coverCacheBytes = 0;
      _failed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SettingsCard(
      title: l10n.settingsStorageCache,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SettingsInfoRow(
            key: const ValueKey<String>('settings-cache-size'),
            label: l10n.diagnosticsCacheSize,
            value: _failed
                ? l10n.diagnosticsNotDetected
                : '${formatCacheMb(_cacheBytes ?? 0)} MB',
          ),
          SettingsInfoRow(
            key: const ValueKey<String>('settings-cover-cache-size'),
            label: l10n.diagnosticsCoverCache,
            value: _failed
                ? l10n.diagnosticsNotDetected
                : '${formatCacheMb(_coverCacheBytes ?? 0)} MB',
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SettingsActionButton(
                key: const ValueKey<String>('settings-clear-cache'),
                label: l10n.diagnosticsClearCache,
                icon: Icons.cleaning_services_outlined,
                onPressed: () => unawaited(_clear()),
              ),
              SettingsActionButton(
                key: const ValueKey<String>('settings-clear-cover-cache'),
                label: l10n.diagnosticsClearCoverCache,
                icon: Icons.photo_library_outlined,
                onPressed: () => unawaited(_clearCover()),
              ),
            ],
          ),
          if (_preloadEvents.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              'preload events',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              _preloadEvents.join('\n'),
              key: const ValueKey<String>('diagnostics-preload-events'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontSize: 10,
                  ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Settings → Diagnostics: platform facts, identity, cache and a health log.
///
/// The panel is a plain column so the settings detail pane owns scrolling.
class DiagnosticsPanel extends ConsumerStatefulWidget {
  const DiagnosticsPanel({super.key});

  @override
  ConsumerState<DiagnosticsPanel> createState() => _DiagnosticsPanelState();
}

class _DiagnosticsPanelState extends ConsumerState<DiagnosticsPanel> {
  CodecProbeResult? _probe;
  int _cacheBytes = 0;
  int _coverCacheBytes = 0;
  String? _deviceId;
  bool _loading = true;
  bool _failed = false;
  final List<String> _logs = <String>[];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    CodecProbeResult probe = CodecProbeResult.unavailable;
    try {
      probe = await ref.read(codecProbeProvider).probe();
    } catch (_) {
      probe = CodecProbeResult.unavailable;
    }
    DiagnosticsDto? snapshot;
    try {
      snapshot = await ref.read(bridgeProvider).diagnosticsSnapshot();
    } catch (_) {
      snapshot = null;
    }
    if (!mounted) return;
    setState(() {
      _probe = probe;
      _cacheBytes = snapshot?.cacheBytes ?? 0;
      _coverCacheBytes = snapshot?.coverCacheBytes ?? 0;
      _deviceId = snapshot?.deviceId;
      _failed = snapshot == null;
      _loading = false;
    });
  }

  Future<void> _reregister() async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    String line;
    String? deviceId;
    try {
      deviceId = await ref.read(bridgeProvider).resetDeviceIdentity();
      line = '${l10n.diagnosticsReregister} · ${l10n.commonConfirm}';
    } catch (_) {
      line = '${l10n.diagnosticsReregister} · ${l10n.errorTitle}';
    }
    if (!mounted) return;
    setState(() {
      if (deviceId != null) _deviceId = deviceId;
      _logs.add('${_stamp()} · $line');
    });
  }

  Future<void> _clearCache() async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    int cleared = 0;
    var failed = false;
    try {
      cleared = await ref.read(bridgeProvider).clearImageCache();
      // Also clear Flutter's in-memory decoded image cache.
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      if (!failed) _cacheBytes = 0;
      _logs.add(
        '${_stamp()} · ${l10n.diagnosticsClearCache} · '
        '${failed ? l10n.errorTitle : '${formatCacheMb(cleared)} MB'}',
      );
    });
  }

  Future<void> _healthProbe() async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final Bridge bridge = ref.read(bridgeProvider);

    String ping;
    try {
      final String pong = await bridge.ping();
      ping = 'ping ${pong == 'pong' ? 'ok' : 'pong=$pong'}';
    } catch (_) {
      ping = 'ping failed';
    }

    String streams = 'streams ?';
    int? cacheBytes;
    int? coverCacheBytes;
    try {
      final DiagnosticsDto snapshot = await bridge.diagnosticsSnapshot();
      streams = 'streams ${snapshot.activeStreams}';
      cacheBytes = snapshot.cacheBytes;
      coverCacheBytes = snapshot.coverCacheBytes;
    } catch (_) {
      streams = 'streams ?';
    }

    if (!mounted) return;
    setState(() {
      if (cacheBytes != null) _cacheBytes = cacheBytes;
      if (coverCacheBytes != null) _coverCacheBytes = coverCacheBytes;
      _logs.add(
        '${_stamp()} · ${l10n.diagnosticsHealthProbe} · $ping · $streams · '
        'cache ${formatCacheMb(cacheBytes ?? _cacheBytes)} MB',
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final settings = ref.watch(settingsProvider);
    final CodecProbeResult? probe = _probe;
    final bool detected = probe?.available ?? false;

    final String apiLevel = detected && probe!.apiLevel > 0
        ? 'API ${probe.apiLevel}'
        : l10n.diagnosticsNotDetected;
    final String abi = detected && probe!.abi.isNotEmpty
        ? probe.abi
        : l10n.diagnosticsNotDetected;
    final String backend = defaultTargetPlatform == TargetPlatform.iOS
        ? 'AVPlayer'
        : '${settings.playerBackend == PlayerBackend.mpv ? "libmpv" : "Media3 ExoPlayer"} (${_decodeLabel(l10n, settings.decodeMode)})';
    final String decoders = detected && probe!.decoders.isNotEmpty
        ? probe.decoders.join(', ')
        : l10n.diagnosticsNotDetected;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SettingsCard(
          title: l10n.settingsDiagnostics,
          child: _loading
              ? Text(
                  l10n.commonLoading,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: tokens.labelSecondary,
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SettingsInfoRow(
                      label: l10n.diagnosticsApiLevel,
                      value: apiLevel,
                    ),
                    SettingsInfoRow(
                      label: l10n.diagnosticsCpuAbi,
                      value: abi,
                    ),
                    SettingsInfoRow(
                      label: l10n.diagnosticsPlayerBackend,
                      value: backend,
                    ),
                    SettingsInfoRow(
                      label: l10n.diagnosticsDecoders,
                      value: decoders,
                    ),
                    SettingsInfoRow(
                      label: l10n.diagnosticsIdentity,
                      value: _failed
                          ? l10n.diagnosticsNotDetected
                          : (_deviceId ?? l10n.diagnosticsNotDetected),
                    ),
                    SettingsInfoRow(
                      label: l10n.diagnosticsCacheSize,
                      value: '${formatCacheMb(_cacheBytes)} MB',
                    ),
                    SettingsInfoRow(
                      label: l10n.diagnosticsCoverCache,
                      value: '${formatCacheMb(_coverCacheBytes)} MB',
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 16),
        // Phase 0 of the performance plan: live UI frame timing. Only these
        // rows are live — the panel itself still loads once and re-renders on
        // user action, so this ValueListenableBuilder never rebuilds the rest.
        SettingsCard(
          title: 'UI frame timing (last 120 frames)',
          child: ValueListenableBuilder<FrameStats>(
            valueListenable: FrameStatsCollector.instance.listenable,
            builder: (BuildContext context, FrameStats stats, _) {
              if (stats.sampleCount == 0) {
                return Text(
                  l10n.commonEmpty,
                  style: TextStyle(
                    fontSize: RedfruitTokens.tvBodyMedium,
                    fontWeight: FontWeight.w400,
                    color: tokens.labelTertiary,
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SettingsInfoRow(
                    label: 'UI frame p50 / p90 / max',
                    value:
                        '${stats.p50Ms.toStringAsFixed(1)} / '
                        '${stats.p90Ms.toStringAsFixed(1)} / '
                        '${stats.maxMs.toStringAsFixed(1)} ms',
                  ),
                  SettingsInfoRow(
                    label: 'Build p90',
                    value: '${stats.buildMsP90.toStringAsFixed(1)} ms',
                  ),
                  SettingsInfoRow(
                    label: 'Raster p90',
                    value: '${stats.rasterMsP90.toStringAsFixed(1)} ms',
                  ),
                  SettingsInfoRow(
                    label: 'Frames over 16.7 ms',
                    value: '${stats.droppedOver16} / ${stats.sampleCount}',
                  ),
                  SettingsInfoRow(
                    label: 'Frames over 33 ms',
                    value: '${stats.droppedOver33} / ${stats.sampleCount}',
                  ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 16),
        SettingsCard(
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SettingsActionButton(
                key: const ValueKey<String>('diagnostics-reregister'),
                label: l10n.diagnosticsReregister,
                icon: Icons.badge_outlined,
                onPressed: () => unawaited(_reregister()),
              ),
              SettingsActionButton(
                key: const ValueKey<String>('diagnostics-clear-cache'),
                label: l10n.diagnosticsClearCache,
                icon: Icons.cleaning_services_outlined,
                onPressed: () => unawaited(_clearCache()),
              ),
              SettingsActionButton(
                key: const ValueKey<String>('diagnostics-health-probe'),
                label: l10n.diagnosticsHealthProbe,
                icon: Icons.monitor_heart_outlined,
                onPressed: () => unawaited(_healthProbe()),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SettingsCard(
          title: l10n.diagnosticsLogs,
          child: Container(
            key: const ValueKey<String>('diagnostics-logs'),
            constraints: const BoxConstraints(minHeight: 64),
            child: _logs.isEmpty
                ? Text(
                    l10n.commonEmpty,
                    style: TextStyle(
                      fontSize: RedfruitTokens.tvBodyMedium,
                      fontWeight: FontWeight.w400,
                      color: tokens.labelTertiary,
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (final String line in _logs)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Text(
                            line,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w400,
                              color: tokens.labelSecondary,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

/// `12.3` style megabytes used by every cache readout.
String formatCacheMb(int bytes) =>
    (bytes / (1024 * 1024)).toStringAsFixed(1);

String _decodeLabel(AppLocalizations l10n, DecodeMode mode) {
  switch (mode) {
    case DecodeMode.auto:
      return l10n.decodeModeAuto;
    case DecodeMode.hardware:
      return l10n.decodeModeHardware;
    case DecodeMode.software:
      return l10n.decodeModeSoftware;
  }
}

String _stamp() {
  final DateTime now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
}
