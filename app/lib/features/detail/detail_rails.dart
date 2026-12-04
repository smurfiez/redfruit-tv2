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

  @override
  Widget build(BuildContext context) {
    return FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: SingleChildScrollView(
        key: ValueKey<String>('$keyPrefix-rail'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: <Widget>[
            for (int i = 0; i < items.length; i++)
              Padding(
                padding: EdgeInsets.only(
                  right: i == items.length - 1 ? 0 : 12,
                ),
                child: AppleTvFocusCard(
                  key: ValueKey<String>('$keyPrefix-card-${items[i].id}'),
                  width: 132,
                  height: 198,
                  imageUrl: items[i].coverUrl,
                  title: items[i].title,
                  badge: items[i].badge,
                  onSelect: items[i].onSelect,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
