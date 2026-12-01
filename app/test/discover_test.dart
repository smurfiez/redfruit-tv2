// SPDX-License-Identifier: GPL-3.0-only
// Discover widget tests: category resets and the collapsible topic filters.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/features/discover/discover_screen.dart';

import 'support/harness.dart';

void main() {
  testWidgets('discover_category_switch_resets_cursor_and_reloads', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());

    final firstPage = harness.bridge.callsTo('discover_feed').toList();
    expect(firstPage, hasLength(1));
    expect(firstPage.single.args['categoryId'], 'cat-hot');
    expect(firstPage.single.args['page'], 1);
    expect(firstPage.single.args['cursor'], isNull);

    // The active tab is autofocused; RIGHT then OK activates "New".
    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.press(tester, LogicalKeyboardKey.select);
    await harness.advance(tester, const Duration(milliseconds: 50));

    final calls = harness.bridge.callsTo('discover_feed').toList();
    expect(calls, hasLength(2));
    expect(calls.last.args['categoryId'], 'cat-new');
    expect(calls.last.args['page'], 1);
    expect(calls.last.args['cursor'], isNull);
  });

  testWidgets('discover_filters_start_collapsed_and_toggle_open', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());

    expect(find.text('Revenge'), findsNothing);
    expect(find.byKey(const ValueKey<String>('discover-topic-all')), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey<String>('discover-filters-toggle')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Revenge'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('discover-topic-all')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('discover-filters-toggle')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Revenge'), findsNothing);
  });
}
