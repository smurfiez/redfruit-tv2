// SPDX-License-Identifier: GPL-3.0-only
// Reusable image loader that resolves the Rust loopback proxy URL once and
// caches it, so list/rail items never re-resolve the proxy on every rebuild.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/bridge.dart';
import '../core/cover_image_cache.dart';
import '../di.dart';

/// Loads an image through the Rust image proxy, caching the resolved loopback
/// URL in widget state (backed by [CoverImageCache]) instead of recreating a
/// `FutureBuilder` future on every build.
///
/// The raw upstream URL never reaches [Image.network]; only the loopback proxy
/// URL does.
class ProxyImage extends ConsumerStatefulWidget {
  const ProxyImage({
    super.key,
    required this.rawUrl,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.filterQuality = FilterQuality.low,
    this.gaplessPlayback = false,
    this.placeholder,
  });

  final String rawUrl;
  final BoxFit fit;
  final int? cacheWidth;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;

  /// Shown while the proxy URL resolves and when loading fails. Defaults to a
  /// `bgGrouped` fill.
  final Widget Function(BuildContext context)? placeholder;

  @override
  ConsumerState<ProxyImage> createState() => _ProxyImageState();
}

class _ProxyImageState extends ConsumerState<ProxyImage> {
  String? _resolvedUrl;

  @override
  void initState() {
    super.initState();
    _syncUrl();
  }

  @override
  void didUpdateWidget(covariant ProxyImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rawUrl != widget.rawUrl) _syncUrl();
  }

  void _syncUrl() {
    final raw = widget.rawUrl;
    if (raw.isEmpty) {
      _resolvedUrl = null;
      return;
    }
    final bridge = ref.read(bridgeProvider);
    final cached = CoverImageCache.peek(bridge, raw);
    if (cached != null && cached.isNotEmpty) {
      _resolvedUrl = cached;
      return;
    }
    _resolvedUrl = null;
    unawaited(_resolve(bridge, raw));
  }

  Future<void> _resolve(Bridge bridge, String raw) async {
    try {
      final url = await CoverImageCache.resolve(bridge, raw);
      if (url.isEmpty) return;
      if (!mounted || widget.rawUrl != raw) return;
      setState(() => _resolvedUrl = url);
    } catch (_) {
      // Keep the placeholder visible when proxy resolution fails.
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = _resolvedUrl;
    if (url == null || url.isEmpty) {
      final placeholder = widget.placeholder;
      return placeholder?.call(context) ??
          const ColoredBox(color: Color(0xFF1E2028), child: SizedBox.expand());
    }
    return Image.network(
      url,
      fit: widget.fit,
      cacheWidth: widget.cacheWidth,
      filterQuality: widget.filterQuality,
      gaplessPlayback: widget.gaplessPlayback,
      errorBuilder: (BuildContext _, Object _, StackTrace? _) {
        final placeholder = widget.placeholder;
        return placeholder?.call(context) ??
            const ColoredBox(color: Color(0xFF1E2028), child: SizedBox.expand());
      },
      loadingBuilder: (BuildContext _, Widget child, ImageChunkEvent? progress) {
        if (progress == null) return child;
        final placeholder = widget.placeholder;
        return placeholder?.call(context) ??
            const ColoredBox(color: Color(0xFF1E2028), child: SizedBox.expand());
      },
    );
  }
}