// SPDX-License-Identifier: GPL-3.0-only
// Search screen: D-pad typing, debounced suggestions, phone input and states.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:redfruit_tv/app.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/core/codec_probe.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/lan_ip.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/data/secure_store.dart';
import 'package:redfruit_tv/data/settings_store.dart';
import 'package:redfruit_tv/di.dart';
import 'package:redfruit_tv/features/home/home_screen.dart';
import 'package:redfruit_tv/features/search/search_controller.dart';
import 'package:redfruit_tv/features/search/search_screen.dart';
import 'package:redfruit_tv/features/search/tv_keyboard.dart';
import 'package:redfruit_tv/router.dart';

import 'support/harness.dart';

/// Presses one focusable key and lets the frame that follows commit.
Future<void> _tapKey(WidgetTester tester, String key) async {
  final Finder finder = find.byKey(ValueKey<String>(key));
  expect(finder, findsOneWidget, reason: 'missing key $key');
  await tester.tap(finder);
  await tester.pump();
}

SeriesCardDto _resultCard(String id) => SeriesCardDto(
  id: id,
  title: 'Result $id',
  coverUrl: 'https://cdn.test/$id.jpg',
  badge: '10 ep',
  tags: const <String>[],
  episodeCount: 10,
  upcoming: false,
);

/// Pumps the real `RedfruitApp` with only fake seams, so a phone delivery must
/// travel through the global receiver and the real router.
Future<ProviderContainer> _pumpApp(WidgetTester tester, FakeBridge bridge) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final AppDatabase database = AppDatabase.memory();
  addTearDown(database.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        bridgeProvider.overrideWithValue(bridge),
        playerControllerProvider.overrideWithValue(FakePlayerController()),
        databaseProvider.overrideWithValue(database),
        secureStoreProvider.overrideWithValue(InMemorySecureStore()),
        settingsStoreProvider.overrideWithValue(
          SettingsStore(MapSettingsPersistence()),
        ),
        codecProbeProvider.overrideWithValue(FakeCodecProbe()),
        lanIpv4Provider.overrideWith((Ref ref) async => '192.168.1.20'),
      ],
      child: const RedfruitApp(),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(RedfruitApp)));
}

/// Page 1 holds only 6 hits but claims more pages: the first screen must fill
/// itself by prefetching page 2 right after submit.
class _ShortFirstPageSearchBridge extends FakeBridge {
  @override
  Future<CatalogPageDto> search({required String query, required int page}) {
    if (!failures.containsKey('search')) {
      respond(
        'search',
        CatalogPageDto(
          items: page == 1
              ? <SeriesCardDto>[
                  for (var i = 0; i < 6; i++) _resultCard('short-$i'),
                ]
              : <SeriesCardDto>[
                  for (var i = 6; i < 14; i++) _resultCard('short-$i'),
                ],
          page: page,
          hasMore: page == 1,
        ),
      );
    }
    return super.search(query: query, page: page);
  }
}

/// Simulates the upstream bug where the search envelope echoes page 1 while
/// still serving fresh (unique) pages: the requested page must advance.
class _EchoPageOneSearchBridge extends FakeBridge {
  int requests = 0;

  @override
  Future<CatalogPageDto> search({required String query, required int page}) {
    if (!failures.containsKey('search')) {
      requests += 1;
      final int start = (requests - 1) * 12;
      respond(
        'search',
        CatalogPageDto(
          items: <SeriesCardDto>[
            for (var i = 0; i < 12; i++) _resultCard('echo-${start + i}'),
          ],
          page: 1,
          hasMore: requests < 3,
        ),
      );
    }
    return super.search(query: query, page: page);
  }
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
      bridge: FakeBridge(
        phoneInputQueue: <PhoneInputPollDto?>[
          PhoneInputPollDto(
            query: PhoneInputQueryDto(seq: 1, query: 'fake variety'),
          ),
        ],
      ),
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => '192.168.1.20'),
      ],
    );
    await h.pump(tester, const SearchScreen());

    // The QR and its label both render the static URL from the global session.
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is QrImageView &&
            widget.key == const ValueKey<String>('search-phone-qr'),
      ),
      findsOneWidget,
    );
    expect(
      find.text('http://192.168.1.20:9/phone'),
      findsOneWidget,
    );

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
    expect(h.bridge.phoneInputStopped, isFalse);
    expect(h.bridge.callCount('stop_phone_input'), 0);
  });

  testWidgets('phone_input_card_dispose_leaves_static_receiver_running', (
    tester,
  ) async {
    final TestHarness h = TestHarness(
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => '192.168.1.20'),
      ],
    );
    await h.pump(tester, const SearchScreen());
    await h.advance(tester, const Duration(milliseconds: 450));
    expect(h.bridge.callCount('start_phone_input'), 1);
    expect(find.byKey(const ValueKey<String>('search-phone-qr')), findsOneWidget);

    await h.show(tester, const SizedBox.shrink());
    expect(h.bridge.callCount('stop_phone_input'), 0);
    expect(h.bridge.phoneInputStopped, isFalse);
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
      bridge: FakeBridge(
        phoneInputQueue: <PhoneInputPollDto?>[
          PhoneInputPollDto(
            query: PhoneInputQueryDto(seq: 1, query: 'fake variety'),
          ),
        ],
      ),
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

    expect(
      h.bridge.callsTo('search').map((call) => call.args['query']),
      contains('fake'),
    );
    expect(_primaryFocusInside(tester, 'search-results'), isTrue);

    // External phone input updates the TextField controller and submits search.
    await h.advance(tester, const Duration(milliseconds: 1100));
    final TextField field = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('search-query')),
    );
    expect(field.controller?.text, 'fake variety');
    expect(h.bridge.callsTo('search').last.args['query'], 'fake variety');

    await h.show(tester, const SizedBox.shrink());
    expect(h.bridge.phoneInputStopped, isFalse);
    expect(h.bridge.callCount('stop_phone_input'), 0);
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

  testWidgets('search_short_first_page_auto_prefetches_page_2', (tester) async {
    final _ShortFirstPageSearchBridge bridge = _ShortFirstPageSearchBridge();
    final TestHarness h = TestHarness(
      bridge: bridge,
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => null),
      ],
    );
    await h.pump(tester, const SearchScreen());

    for (final String letter in <String>['F', 'A', 'K', 'E']) {
      await _tapKey(tester, 'search-key-$letter');
    }
    await _tapKey(tester, 'search-key-submit');
    await tester.pumpAndSettle();

    // Only 6 hits came back with hasMore: page 2 was pulled automatically.
    expect(h.bridge.callCount('search'), 2);
    expect(h.bridge.callsTo('search').toList()[1].args['page'], 2);

    final SearchState state = h.container.read(searchControllerProvider);
    expect(state.results, hasLength(14));
    expect(state.page, 2);
    expect(state.hasMore, isFalse);
    expect(
      find.byKey(const ValueKey<String>('search-loading-more')),
      findsNothing,
      reason: 'the progress tile must disappear once the prefetch settles',
    );

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('search_loadMore_advances_past_stuck_upstream_page', (
    tester,
  ) async {
    final _EchoPageOneSearchBridge bridge = _EchoPageOneSearchBridge();
    final TestHarness h = TestHarness(
      bridge: bridge,
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => null),
      ],
    );
    await h.pump(tester, const SearchScreen());

    final SearchQueryController controller = h.container.read(
      searchControllerProvider.notifier,
    );
    await controller.submit(query: 'fake');
    // 12 hits: not a short page, so no auto-prefetch fires.
    expect(h.bridge.callCount('search'), 1);

    // Upstream keeps echoing page 1; the requested page must still advance.
    await controller.loadMore();
    await controller.loadMore();
    expect(
      h.bridge.callsTo('search').map((call) => call.args['page']),
      <Object>[1, 2, 3],
    );

    final SearchState state = h.container.read(searchControllerProvider);
    expect(state.page, 3);
    expect(state.results, hasLength(36));
    expect(state.hasMore, isFalse);

    // Past the last page, loadMore is a no-op.
    await controller.loadMore();
    expect(h.bridge.callCount('search'), 3);

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('search_duplicate_only_page_stops_pagination', (tester) async {
    final FakeBridge bridge = FakeBridge();
    bridge.respond(
      'search',
      CatalogPageDto(
        items: <SeriesCardDto>[
          for (var i = 0; i < 12; i++) _resultCard('dup-$i'),
        ],
        page: 1,
        hasMore: true,
      ),
    );
    final TestHarness h = TestHarness(
      bridge: bridge,
      extraOverrides: <Override>[
        lanIpv4Provider.overrideWith((Ref ref) async => null),
      ],
    );
    await h.pump(tester, const SearchScreen());

    final SearchQueryController controller = h.container.read(
      searchControllerProvider.notifier,
    );
    await controller.submit(query: 'fake');

    // Page 2 repeats page 1's ids: a duplicate-only batch is the end, even
    // though upstream still claims has_more.
    bridge.respond(
      'search',
      CatalogPageDto(
        items: <SeriesCardDto>[
          for (var i = 0; i < 12; i++) _resultCard('dup-$i'),
        ],
        page: 2,
        hasMore: true,
      ),
    );
    await controller.loadMore();

    final SearchState state = h.container.read(searchControllerProvider);
    expect(state.results, hasLength(12), reason: 'duplicates are deduplicated');
    expect(state.hasMore, isFalse);
    expect(h.bridge.callCount('search'), 2);

    await controller.loadMore();
    expect(h.bridge.callCount('search'), 2, reason: 'no refetch past the end');

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('phone_query_navigates_from_home_and_runs_search', (tester) async {
    final FakeBridge bridge = FakeBridge();
    final ProviderContainer container = await _pumpApp(tester, bridge);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(bridge.callCount('start_phone_input'), 1);

    // Queue the answer only after the starting route is verified: a 400 ms
    // poll can fire while the initial frames settle.
    bridge.phoneInputQueue.add(
      PhoneInputPollDto(
        query: PhoneInputQueryDto(seq: 1, query: '  app phone hit  '),
      ),
    );
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();

    final router = container.read(routerProvider);
    expect(router.state.uri.path, '/search');
    expect(router.state.uri.queryParameters['q'], 'app phone hit');
    expect(router.state.uri.queryParameters['seq'], '1');
    expect(find.byType(SearchScreen), findsOneWidget);
    expect(bridge.callCount('search'), 1);
    expect(bridge.callsTo('search').last.args['query'], 'app phone hit');
    expect(bridge.callCount('stop_phone_input'), 0);
  });

  testWidgets('phone_query_from_detail_replaces_playback_route', (tester) async {
    final FakeBridge bridge = FakeBridge();
    final ProviderContainer container = await _pumpApp(tester, bridge);
    container.read(routerProvider).go('/detail/s1');
    await tester.pumpAndSettle();
    expect(container.read(routerProvider).state.uri.path, '/detail/s1');

    bridge.phoneInputQueue.add(
      PhoneInputPollDto(
        query: PhoneInputQueryDto(seq: 1, query: 'detail phone hit'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();

    expect(container.read(routerProvider).state.uri.path, '/search');
    expect(find.byType(SearchScreen), findsOneWidget);
    expect(bridge.callCount('search'), 1);
    expect(bridge.callsTo('search').last.args['query'], 'detail phone hit');
  });
}
