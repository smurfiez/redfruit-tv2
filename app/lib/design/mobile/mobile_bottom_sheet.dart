// SPDX-License-Identifier: GPL-3.0-only
// Bottom sheet shell for the phone UI: glassed, draggable, one header shape.

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../liquid_glass.dart';
import '../theme_tokens.dart';

/// Presents a glass bottom sheet sized between [minSize] and [maxSize] of the
/// screen, opening at [initialSize].
///
/// [builder] receives the sheet's [ScrollController]; the scroll view it builds
/// must use that controller so dragging the sheet and scrolling the content
/// stay on one gesture arena.
Future<T?> showMobileSheet<T>({
  required BuildContext context,
  required String title,
  required Widget Function(BuildContext context, ScrollController controller)
  builder,
  double initialSize = 0.58,
  double minSize = 0.40,
  double maxSize = 0.90,
  Widget? trailingAction,
}) {
  final initial = initialSize.clamp(minSize, maxSize);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    useSafeArea: true,
    enableDrag: true,
    builder: (BuildContext sheetContext) {
      return DraggableScrollableSheet(
        initialChildSize: initial,
        minChildSize: minSize,
        maxChildSize: maxSize,
        expand: false,
        builder: (BuildContext context, ScrollController controller) {
          return _MobileSheetShell(
            title: title,
            controller: controller,
            trailingAction: trailingAction,
            builder: builder,
          );
        },
      );
    },
  );
}

class _MobileSheetShell extends StatelessWidget {
  const _MobileSheetShell({
    required this.title,
    required this.controller,
    required this.trailingAction,
    required this.builder,
  });

  final String title;
  final ScrollController controller;
  final Widget? trailingAction;
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    return LiquidGlassSurface(
      variant: GlassVariant.regular,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(height: 8),
          Semantics(
            label: 'Resize sheet',
            child: Container(
              width: 36,
              height: 5,
              decoration: BoxDecoration(
                color: tokens.labelTertiary.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 8, 4),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: tokens.labelPrimary,
                    ),
                  ),
                ),
                if (trailingAction != null) ?trailingAction,
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Semantics(
                    button: true,
                    label: l10n.commonClose,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => Navigator.of(context).maybePop(),
                      child: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: tokens.labelSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: tokens.separator),
          Expanded(child: builder(context, controller)),
        ],
      ),
    );
  }
}
