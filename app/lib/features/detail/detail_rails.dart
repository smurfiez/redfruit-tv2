// SPDX-License-Identifier: GPL-3.0-only
// Horizontal poster rail shared by the detail screen's related and producer rows.

import 'package:flutter/material.dart';

import '../../design/tv_focus_card.dart';

/// One poster in a [DetailPosterRail].
class DetailRailItem {
  const DetailRailItem({
    required this.id,
    required this.title,
    required this.coverUrl,
    required this.onSelect,
    this.badge,
  });

  final String id;
  final String title;
  final String coverUrl;
  final String? badge;
  final VoidCallback onSelect;
}

/// A D-pad ordered 132x198 poster rail.
///
/// Keys are `<keyPrefix>-rail` and `<keyPrefix>-card-<id>`, so tests can target
/// one rail per detail section. Each card scrolls both the rail and the page
/// into view on focus through [AppleTvFocusCard]'s own `ensureFocusVisible`.
class DetailPosterRail extends StatelessWidget {
  const DetailPosterRail({
    super.key,
    required this.keyPrefix,
    required this.items,
  });

  final String keyPrefix;
  final List<DetailRailItem> items;

  /// 132 dp card + 20 dp of reserved focus margin (see [AppleTvFocusCard]).
  static const double _cardExtent = 152;

  /// Gap between two cards; folded into the list's item extent.
  static const double _gap = 12;

  /// 132x198 card + 20 dp focus margin + 12 dp of vertical rail padding.
  static const double _railHeight = 230;

  @override
  Widget build(BuildContext context) {
    return FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: SizedBox(
        height: _railHeight,
        // Built lazily on purpose: a related-works rail can hold 30+ posters,
        // and mounting every one of them in the detail page's first frame
        // decodes and uploads all 30 covers at once, freezing the remote for
        // seconds on Android 7 TV hardware. The horizontal list only builds the
        // visible window (plus cache extent), and focus scrolling still works
        // because AppleTvFocusCard calls ensureFocusVisible when it is focused.
        child: ListView.builder(
          key: ValueKey<String>('$keyPrefix-rail'),
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 6),
          itemExtent: _cardExtent + _gap,
          itemCount: items.length,
          itemBuilder: (BuildContext context, int index) {
            final DetailRailItem item = items[index];
            return Padding(
              padding: const EdgeInsets.only(right: _gap),
              child: AppleTvFocusCard(
                key: ValueKey<String>('$keyPrefix-card-${item.id}'),
                width: 132,
                height: 198,
                // A 198 px poster on a 240 dpi TV never needs a 360 px decode.
                cacheWidth: 200,
                imageUrl: item.coverUrl,
                title: item.title,
                badge: item.badge,
                onSelect: item.onSelect,
              ),
            );
          },
        ),
      ),
    );
  }
}
