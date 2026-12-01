// SPDX-License-Identifier: GPL-3.0-only
// Remembers the last focused card per rail/grid and restores it on re-entry.

import 'package:flutter/material.dart';

/// Restores focus to the exact card the user left, never to index 0.
class TvFocusRestorerController {
  final List<FocusNode> _nodes = <FocusNode>[];
  final List<bool> _wired = <bool>[];
  int? _lastIndex;
  bool _disposed = false;

  /// Index of the last focused child, if any.
  int? get lastIndex => _lastIndex;

  /// Creates and remembers a focus node for [index].
  FocusNode nodeFor(int index, VoidCallback onFocus) {
    while (_nodes.length <= index) {
      _nodes.add(FocusNode());
      _wired.add(false);
    }
    final node = _nodes[index];
    if (!_wired[index]) {
      _wired[index] = true;
      node.addListener(() {
        if (node.hasFocus && !_disposed) {
          _lastIndex = index;
          onFocus();
        }
      });
    }
    return node;
  }

  /// Focuses the remembered child; returns `false` when nothing was focused.
  bool restore() {
    final index = _lastIndex;
    if (index == null || index >= _nodes.length) return false;
    final node = _nodes[index];
    if (!node.canRequestFocus) return false;
    node.requestFocus();
    return true;
  }

  void dispose() {
    _disposed = true;
    for (final node in _nodes) {
      node.dispose();
    }
    _nodes.clear();
    _wired.clear();
  }
}

/// Wraps a rail or grid so `UP` to the nav bar and `DOWN` back restores focus.
class TvFocusRestorer extends StatefulWidget {
  const TvFocusRestorer({
    super.key,
    required this.itemCount,
    required this.builder,
    this.controller,
  });

  final int itemCount;
  final Widget Function(
    BuildContext context,
    TvFocusRestorerController controller,
  ) builder;
  final TvFocusRestorerController? controller;

  @override
  State<TvFocusRestorer> createState() => _TvFocusRestorerState();
}

class _TvFocusRestorerState extends State<TvFocusRestorer> {
  late final TvFocusRestorerController _controller =
      widget.controller ?? TvFocusRestorerController();
  late final bool _ownsController = widget.controller == null;

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}

/// Centre-anchored scrolling on focus gain, so the focused card never sits at
/// the clipped edge of a rail.
Future<void> ensureFocusVisible(
  BuildContext context, {
  double alignment = 0.5,
  Duration duration = const Duration(milliseconds: 200),
}) {
  return Scrollable.ensureVisible(
    context,
    alignment: alignment,
    duration: duration,
    curve: Curves.easeOutCubic,
  );
}
