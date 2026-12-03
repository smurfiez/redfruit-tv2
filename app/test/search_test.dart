// SPDX-License-Identifier: GPL-3.0-only
// Search screen: D-pad typing, debounced suggestions, phone input and states.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/lan_ip.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/features/search/search_screen.dart';
import 'package:redfruit_tv/features/search/tv_keyboard.dart';

import 'support/harness.dart';

/// Presses one focusable key and lets the frame that follows commit.
Future<void> _tapKey(WidgetTester tester, String key) async {
  final Finder finder = find.byKey(ValueKey<String>(key));
  expect(finder, findsOneWidget, reason: 'missing key $key');
  await tester.tap(finder);
  await tester.pump();
}

/// Whether the remote's primary focus lives inside the widget keyed [key].
bool _primaryFocusInside(WidgetTester tester, String key) {
  final BuildContext? context =
      tester.binding.focusManager.primaryFocus?.context;
  if (context == null) return false;
  final ValueKey<String> target = ValueKey<String>(key);
  bool found = false;
  context.visitAncestorElements((Element element) {
    if (element.widget.key == target) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

void main() {
  test('lan_resolver_accepts_only_rfc1918_literals', () {
    expect(isPrivateLanIpv4('192.168.1.20'), isTrue);
    expect(isPrivateLanIpv4('10.0.0.7'), isTrue);
    expect(isPrivateLanIpv4('172.16.4.9'), isTrue);
    expect(isPrivateLanIpv4('172.31.255.1'), isTrue);

    expect(isPrivateLanIpv4('172.15.0.1'), isFalse);
    expect(isPrivateLanIpv4('8.8.8.8'), isFalse);
    expect(isPrivateLanIpv4('127.0.0.1'), isFalse);
    expect(isPrivateLanIpv4('192.168.1.256'), isFalse);
    expect(isPrivateLanIpv4('not-an-ip'), isFalse);
  });

  testWidgets('typing_updates_suggestions_and_submit_focuses_results', (
    tester,
  ) async {
    final TestHarness h = TestHarness(
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => null),
      ],
    );
    await h.pump(tester, const SearchScreen());

    expect(
      _primaryFocusInside(tester, 'search-key-A'),
      isTrue,
      reason: 'the D-pad must land on the keyboard without a pointer',
    );

    for (final String letter in <String>['F', 'A', 'K', 'E']) {
      await _tapKey(tester, 'search-key-$letter');
    }
    await h.advance(tester, const Duration(milliseconds: 300));

    expect(h.bridge.callsTo('suggest').last.args['query'], 'fake');
    expect(
      find.byKey(const ValueKey<String>('search-suggestion-0')),
      findsOneWidget,
    );

    await _tapKey(tester, 'search-key-submit');
    await tester.pumpAndSettle();

    expect(h.bridge.callCount('search'), 1);
    expect(h.bridge.callsTo('search').last.args['query'], 'fake');
    expect(
      _primaryFocusInside(tester, 'search-results'),
      isTrue,
      reason: 'a successful submit must hand the remote to the first poster',
    );

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('lan_phone_input_query_populates_and_submits_search', (
    tester,
  ) async {
    final TestHarness h = TestHarness(
      bridge: FakeBridge(phoneInputQueue: <String?>['fake variety']),
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => '192.168.1.20'),
      ],
    );
    await h.pump(tester, const SearchScreen());
    await h.advance(tester, const Duration(milliseconds: 1100));

    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey<String>('search-query')))
          .data,
      'fake variety',
    );
    expect(h.bridge.callCount('search'), greaterThanOrEqualTo(1));
    expect(h.bridge.callsTo('search').last.args['query'], 'fake variety');
    expect(
      find.byKey(const ValueKey<String>('search-results')),
      findsOneWidget,
    );

    await h.show(tester, const SizedBox.shrink());
    expect(h.bridge.phoneInputStopped, isTrue);
  });

  testWidgets('empty_search_shows_non_error_empty_state', (tester) async {
    final TestHarness h = TestHarness(
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => null),
      ],
    );
    h.bridge.respond(
      'search',
      const CatalogPageDto(items: <SeriesCardDto>[], page: 1, hasMore: false),
    );
    await h.pump(tester, const SearchScreen());

    for (final String letter in <String>['F', 'A', 'K', 'E']) {
      await _tapKey(tester, 'search-key-$letter');
    }
    await _tapKey(tester, 'search-key-submit');
    await tester.pumpAndSettle();

    expect(find.text('No results found'), findsOneWidget);
    expect(find.text('Try a different keyword'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('search-explore-home')),
      findsOneWidget,
    );
    expect(find.text('Explore Home'), findsOneWidget);

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('system_ime_mode_types_suggests_submits_and_focuses_results', (
    tester,
  ) async {
    final TestHarness h = TestHarness(
      preferences: <String, Object>{
        SettingsPersistence.searchUseSystemImeKey: true,
      },
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => null),
      ],
    );
    await h.pump(tester, const SearchScreen());

    expect(find.byType(TvKeyboard), findsNothing);
    expect(find.byKey(const ValueKey<String>('search-key-A')), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('search-ime-submit')),
      findsOneWidget,
    );
    expect(
      _primaryFocusInside(tester, 'search-query'),
      isTrue,
      reason: 'the system IME TextField must receive initial focus',
    );

    await tester.enterText(
      find.byKey(const ValueKey<String>('search-query')),
      'fake',
    );
    await h.advance(tester, const Duration(milliseconds: 300));

    expect(h.bridge.callsTo('suggest').last.args['query'], 'fake');
    expect(
      find.byKey(const ValueKey<String>('search-suggestion-0')),
      findsOneWidget,
    );

    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(h.bridge.callCount('search'), 1);
    expect(h.bridge.callsTo('search').last.args['query'], 'fake');
    expect(
      _primaryFocusInside(tester, 'search-results'),
      isTrue,
      reason: 'IME submit action must move focus to the first poster',
    );

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('system_ime_mode_submit_button_and_phone_sync', (tester) async {
    final TestHarness h = TestHarness(
      bridge: FakeBridge(phoneInputQueue: <String?>['fake variety']),
      preferences: <String, Object>{
        SettingsPersistence.searchUseSystemImeKey: true,
      },
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => '192.168.1.20'),
      ],
    );
    await h.pump(tester, const SearchScreen());

    await tester.enterText(
      find.byKey(const ValueKey<String>('search-query')),
      'fake',
    );
    await _tapKey(tester, 'search-ime-submit');
    await tester.pumpAndSettle();

    expect(h.bridge.callsTo('search').last.args['query'], 'fake');
    expect(_primaryFocusInside(tester, 'search-results'), isTrue);

    // External phone input updates the TextField controller and submits search.
    await h.advance(tester, const Duration(milliseconds: 1100));
    final TextField field = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('search-query')),
    );
    expect(field.controller?.text, 'fake variety');
    expect(h.bridge.callsTo('search').last.args['query'], 'fake variety');

    await h.show(tester, const SizedBox.shrink());
    expect(h.bridge.phoneInputStopped, isTrue);
  });

  testWidgets('system_ime_mode_dpad_navigates_and_reopens_ime', (tester) async {
    final List<String> textInputMethods = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.textInput, (call) async {
          textInputMethods.add(call.method);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.textInput, null),
    );

    final TestHarness h = TestHarness(
      preferences: <String, Object>{
        SettingsPersistence.searchUseSystemImeKey: true,
      },
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => null),
      ],
    );
    await h.pump(tester, const SearchScreen());

    textInputMethods.clear();
    await h.press(tester, LogicalKeyboardKey.select);
    expect(textInputMethods, contains('TextInput.show'));

    // D-pad DOWN from the single-line TextField must reach the Search button.
    await h.press(tester, LogicalKeyboardKey.arrowDown);
    expect(
      _primaryFocusInside(tester, 'search-ime-submit'),
      isTrue,
      reason: 'D-pad DOWN from the TextField must reach search-ime-submit',
    );

    await h.show(tester, const SizedBox.shrink());
  });
}
