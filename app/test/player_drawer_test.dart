// SPDX-License-Identifier: GPL-3.0-only
// Right-edge player drawer: 3-tab switcher, D-pad focus trap, comment cards.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/codec_probe.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/player/fake_player_controller.dart';
import 'package:redfruit_tv/core/player/player_controller.dart';
import 'package:redfruit_tv/core/player/player_factory.dart';
import 'package:redfruit_tv/core/player/switchable_player_controller.dart';
import 'package:redfruit_tv/data/database.dart';
import 'package:redfruit_tv/di.dart';
import 'package:redfruit_tv/data/settings_store.dart' as store;
import 'package:redfruit_tv/features/player/player_drawer.dart';
import 'package:redfruit_tv/features/player/player_viewmodel.dart';

import 'support/harness.dart';

const ValueKey<String> _drawer = ValueKey<String>('player-drawer');
const ValueKey<String> _tabSettings = ValueKey<String>(
  'player-drawer-tab-settings',
);
const ValueKey<String> _tabDanmaku = ValueKey<String>(
  'player-drawer-tab-danmaku',
);
const ValueKey<String> _tabComments = ValueKey<String>(
  'player-drawer-tab-comments',
);
const ValueKey<String> _tabRelated = ValueKey<String>(
  'player-drawer-tab-related',
);

void main() {
  testWidgets('pills_switch_the_active_section_and_call_onSwitchTab', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await _pumpDrawer(tester, h, PlayerDrawerTab.settings);

    // Settings section is live: the speed pills are reachable.
    expect(find.byKey(_drawer), findsOneWidget);
    expect(find.byKey(_tabSettings), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('player-speed-1.0')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey<String>('player-comment-c1')), findsNothing);

    final host = _hostState(tester);
    expect(host.switchCalls, isEmpty);

    await tester.tap(find.byKey(_tabComments));
    await tester.pumpAndSettle();

    // The screen is told about the switch AND the section swapped.
    expect(host.switchCalls, <PlayerDrawerTab>[PlayerDrawerTab.comments]);
    expect(find.byKey(const ValueKey<String>('player-comment-c1')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('player-speed-1.0')),
      findsNothing,
    );

    // The drawer stayed open the whole time (no close in between).
    expect(find.byKey(_drawer), findsOneWidget);
  });

  testWidgets('drawer_opens_with_the_active_tab_pill_autofocused', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await _pumpDrawer(tester, h, PlayerDrawerTab.danmaku);
    await tester.pumpAndSettle();

    final FocusNode focus = FocusManager.instance.primaryFocus!;
    expect(focus, isNotNull);
    // Focus is owned by the injected scope, so it cannot leak to the HUD.
    expect(_hostState(tester).scopeNode.hasFocus, isTrue);
    // ...and it landed on the active tab pill.
    expect(
      _ancestorKeyOf(focus),
      'player-drawer-tab-danmaku',
      reason: 'the active tab pill must hold initial focus',
    );
    expect(find.byKey(_tabDanmaku), findsOneWidget);
  });

  testWidgets(
    'switching_to_comments_tab_loads_comments_without_reopening_the_drawer',
    (WidgetTester tester) async {
      final h = TestHarness();
      await _pumpDrawer(tester, h, PlayerDrawerTab.settings);

      // The drawer opened on settings: no comment fetch yet.
      expect(h.bridge.callCount('comments'), 0);

      final host = _hostState(tester);
      host.switchTo(PlayerDrawerTab.comments);
      await tester.pumpAndSettle();

      // didUpdateWidget picked up the tab change while the drawer stayed open.
      expect(find.byKey(_drawer), findsOneWidget);
      expect(h.bridge.callCount('comments'), 1);
      final BridgeCall call = h.bridge.callsTo('comments').single;
      expect(call.args['seriesId'], 's1');
      expect(call.args['episodeId'], 's1-e1');
      expect(find.byKey(const ValueKey<String>('player-comment-c2')), findsOneWidget);
    },
  );

  testWidgets(
    'comment_cards_are_focusable_and_dpad_traversal_stays_inside_the_drawer',
    (WidgetTester tester) async {
      final List<CommentDto> comments = <CommentDto>[
        for (int i = 1; i <= 12; i++)
          CommentDto(
            id: 'k$i',
            userName: 'Fan $i',
            text: 'comment body $i',
            likes: i,
            createdAtMs: 1700000000000 + i,
          ),
      ];
      final h = TestHarness(
        bridge: FakeBridge(commentFixtures: comments),
      );
      await _pumpDrawer(tester, h, PlayerDrawerTab.comments);
      await tester.pumpAndSettle();

      // Every comment card exposes a focusable node (not just Close / more).
      for (int i = 1; i <= 12; i++) {
        expect(
          find.byKey(ValueKey<String>('player-comment-k$i')),
          findsOneWidget,
        );
      }
      expect(_hostState(tester).scopeNode.hasFocus, isTrue);

      final FocusScopeNode scope = _hostState(tester).scopeNode;
      bool insideDrawer() =>
          FocusManager.instance.primaryFocus!.ancestors.contains(scope);

      // Walk DOWN into the comment list.
      for (int i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(insideDrawer(), isTrue);
      }
      final FocusNode inList = FocusManager.instance.primaryFocus!;
      expect(
        _ancestorKeyOf(inList),
        startsWith('player-comment-'),
        reason: 'DOWN from the tab pills must land on a comment card',
      );

      // Keep walking: focus never leaves the drawer scope.
      for (int i = 0; i < 5; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(insideDrawer(), isTrue);
      }

      // LEFT at the drawer's left edge is swallowed: no HUD leak behind it.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(insideDrawer(), isTrue);

      // UP walks back up through the cards, still trapped.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(insideDrawer(), isTrue);
    },
  );

  testWidgets('related_tab_loads_siblings_once_lazily_inside_the_focus_trap', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await _pumpDrawer(tester, h, PlayerDrawerTab.settings);

    // Nothing is fetched while another pane is open.
    expect(h.bridge.callCount('related_works'), 0);

    _hostState(tester).switchTo(PlayerDrawerTab.related);
    await tester.pumpAndSettle();

    expect(h.bridge.callCount('related_works'), 1);
    expect(h.bridge.callsTo('related_works').single.args['seriesId'], 's1');
    expect(find.byKey(_tabRelated), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('player-related-s2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('player-related-s3')),
      findsOneWidget,
    );

    // Focus is still owned by the injected scope, and DOWN walks into the
    // sibling cards without escaping the drawer.
    final FocusScopeNode scope = _hostState(tester).scopeNode;
    expect(scope.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    final FocusNode down = FocusManager.instance.primaryFocus!;
    expect(down.ancestors.contains(scope), isTrue);
    expect(_ancestorKeyOf(down), startsWith('player-related-'));

    // Re-entering the already-loaded pane does not refetch.
    _hostState(tester).switchTo(PlayerDrawerTab.settings);
    await tester.pumpAndSettle();
    _hostState(tester).switchTo(PlayerDrawerTab.related);
    await tester.pumpAndSettle();
    expect(h.bridge.callCount('related_works'), 1);
  });

  testWidgets('related_cards_render_in_ascending_season_order', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    SeriesCardDto card(String id) => SeriesCardDto(
      id: id,
      title: 'Drama $id',
      coverUrl: 'https://cdn.test/$id.jpg',
      badge: '',
      tags: const <String>[],
      episodeCount: 3,
      upcoming: false,
    );
    // Deliberately out of order, with an unknown season last.
    h.bridge.respond('related_works', <RelatedWorkDto>[
      RelatedWorkDto(series: card('late'), seasonNumber: 5, upcoming: false),
      RelatedWorkDto(series: card('unknown'), upcoming: false),
      RelatedWorkDto(series: card('early'), seasonNumber: 2, upcoming: false),
    ]);

    await _pumpDrawer(tester, h, PlayerDrawerTab.related);
    await tester.pumpAndSettle();

    expect(h.bridge.callCount('related_works'), 1);
    double top(String id) => tester
        .getTopLeft(find.byKey(ValueKey<String>('player-related-$id')))
        .dy;
    expect(top('early'), lessThan(top('late')));
    expect(top('late'), lessThan(top('unknown')));
  });

  testWidgets('related_error_shows_retry_and_retries_exactly_once', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    h.bridge.failWith('related_works');

    await _pumpDrawer(tester, h, PlayerDrawerTab.related);
    await tester.pumpAndSettle();

    const ValueKey<String> retry = ValueKey<String>('player-related-retry');
    expect(h.bridge.callCount('related_works'), 1);
    expect(find.byKey(retry), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'player-related-retry',
      reason: 'the retry pill must take focus so the D-pad can reach it',
    );

    // A parent rebuild must not loop the failed fetch away in "Loading…".
    _hostState(tester).rebuild();
    await tester.pumpAndSettle();
    expect(h.bridge.callCount('related_works'), 1);
    expect(find.byKey(retry), findsOneWidget);

    await tester.tap(find.byKey(retry));
    await tester.pumpAndSettle();
    expect(h.bridge.callCount('related_works'), 2);
    expect(find.byKey(retry), findsOneWidget);
  });

  testWidgets(
    'backend_and_decode_pills_persist_and_reach_the_player',
    (WidgetTester tester) async {
      final h = TestHarness();
      await _pumpDrawer(tester, h, PlayerDrawerTab.settings);
      await tester.pumpAndSettle();

      final Finder mpv = find.byKey(
        const ValueKey<String>('player-backend-mpv'),
      );
      expect(mpv, findsOneWidget);
      await tester.ensureVisible(mpv);
      await tester.pumpAndSettle();
      await tester.tap(mpv);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        h.container.read(store.settingsProvider).playerBackend,
        PlayerBackend.mpv,
      );
      expect(h.settingsStore.load().playerBackend, PlayerBackend.mpv);

      final Finder software = find.byKey(
        const ValueKey<String>('player-decode-mode-software'),
      );
      expect(software, findsOneWidget);
      await tester.ensureVisible(software);
      await tester.pumpAndSettle();
      await tester.tap(software);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        h.container.read(store.settingsProvider).decodeMode,
        DecodeMode.software,
      );
      expect(h.settingsStore.load().decodeMode, DecodeMode.software);
      expect(h.player.decodeModes, contains(DecodeMode.software));
    },
  );

  testWidgets('active_decoder_caption_renders_when_snapshot_names_it', (
    WidgetTester tester,
  ) async {
    final h = TestHarness();
    await _pumpDrawer(tester, h, PlayerDrawerTab.settings);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('player-active-decoder')),
      findsNothing,
    );

    // The view model only subscribes to player snapshots from initialize(),
    // which the drawer host normally skips; start it (pumping rather than
    // bare-awaiting, since its futures complete via microtasks) so the
    // emitted snapshot lands in view-model state.
    final Future<void> initialized =
        _hostState(tester).viewModel.initialize();
    await tester.pumpAndSettle();
    h.player.emit(
      const PlayerSnapshot(decoderName: 'OMX.MTK.VIDEO.DECODER.HEVC'),
    );
    await tester.pump();
    _hostState(tester).rebuild();
    await tester.pumpAndSettle();
    await initialized;

    final Finder caption = find.byKey(
      const ValueKey<String>('player-active-decoder'),
    );
    expect(caption, findsOneWidget);
    await tester.ensureVisible(caption);
    await tester.pumpAndSettle();
    expect(
      find.text('Active Decoder: OMX.MTK.VIDEO.DECODER.HEVC'),
      findsOneWidget,
    );
  });

  test(
    'switching to ExoPlayer software while paused with supportsSwHevc=false '
    'renegotiates AVC without reopening stale HEVC or unpausing',
    () async {
      final bridge = FakeBridge();
      final database = AppDatabase.memory();
      addTearDown(database.close);
      final settingsStore = store.SettingsStore(store.MapSettingsPersistence());
      final codecProbe = FakeCodecProbe(
        result: const CodecProbeResult(
          available: true,
          supportsHevc: true,
          supportsAvc: true,
          supportsSwHevc: false,
        ),
      );
      final delegates = <FakePlayerController>[];
      final container = ProviderContainer(
        overrides: <Override>[
          store.settingsStoreProvider.overrideWithValue(settingsStore),
          playerControllerProvider.overrideWith((Ref ref) {
            final initial = ref.read(store.settingsProvider);
            final controller = SwitchablePlayerController(
              initialBackend: initial.playerBackend,
              initialDecodeMode: initial.decodeMode,
              factory: (PlayerBackend backend, DecodeMode decodeMode) {
                final delegate = FakePlayerController();
                delegates.add(delegate);
                return delegate;
              },
            );
            ref.listen<store.AppSettings>(store.settingsProvider, (
              store.AppSettings? previous,
              store.AppSettings next,
            ) {
              if (previous?.playerBackend == next.playerBackend &&
                  previous?.decodeMode == next.decodeMode) {
                return;
              }
              unawaited(
                controller.configure(
                  backend: next.playerBackend,
                  decodeMode: next.decodeMode,
                ),
              );
            });
            ref.onDispose(controller.dispose);
            return controller;
          }),
        ],
      );
      addTearDown(container.dispose);

      final player =
          container.read(playerControllerProvider) as SwitchablePlayerController;
      final vm = PlayerViewModel(
        bridge: bridge,
        player: player,
        database: database,
        codecProbe: codecProbe,
        persistSettings: (
          store.AppSettings Function(store.AppSettings) change,
        ) => container.read(store.settingsProvider.notifier).update(change),
        settings: container.read(store.settingsProvider),
        seriesId: 's1',
        episodeId: 's1-e1',
      );
      addTearDown(vm.dispose);

      await vm.initialize();
      expect(delegates, hasLength(1));
      final delegate = delegates.single;
      expect(delegate.opens, hasLength(1));
      expect(delegate.opens.single.autoPlay, isTrue);

      // Pause playback at 18 seconds.
      delegate.emit(
        const PlayerSnapshot(
          state: PlayerLifecycle.paused,
          position: Duration(seconds: 18),
          duration: Duration(minutes: 5),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      await vm.setDecodeMode(DecodeMode.software);
      await Future<void>.delayed(Duration.zero);

      expect(
        delegate.decodeModeCalls,
        <({DecodeMode mode, bool reopen})>[
          (mode: DecodeMode.software, reopen: false),
        ],
        reason: 'must not reopen stale HEVC stream before renegotiating AVC',
      );
      final proxyCalls = bridge.callsTo('start_stream_proxy');
      expect(proxyCalls, hasLength(2));
      expect(proxyCalls.first.args['supportsHevc'], isTrue);
      expect(proxyCalls.last.args['supportsHevc'], isFalse);

      expect(
        delegate.opens,
        hasLength(2),
        reason: 'only initial HEVC open + renegotiated AVC open (no double-open)',
      );
      expect(delegate.opens.last.startAt, const Duration(seconds: 18));
      expect(delegate.opens.last.autoPlay, isFalse);
      expect(vm.state.codecLabel, 'AVC');
    },
  );
}

// -----------------------------------------------------------------------------
// Test host
// -----------------------------------------------------------------------------

/// Pumps [PlayerDrawer] in the smallest host that stands in for
/// `player_screen.dart`: it owns the view model, the injected focus scope and
/// the drawer tab, exactly the way the screen coordinates them.
class _DrawerHost extends ConsumerStatefulWidget {
  const _DrawerHost({required this.initialTab});

  final PlayerDrawerTab initialTab;

  @override
  ConsumerState<_DrawerHost> createState() => _DrawerHostState();
}

class _DrawerHostState extends ConsumerState<_DrawerHost> {
  late final PlayerViewModel viewModel;
  late PlayerDrawerTab tab = widget.initialTab;
  final FocusScopeNode scopeNode = FocusScopeNode(
    debugLabel: 'test-drawer-scope',
  );

  /// Every `onSwitchTab` the drawer reported, in order.
  final List<PlayerDrawerTab> switchCalls = <PlayerDrawerTab>[];

  @override
  void initState() {
    super.initState();
    viewModel = PlayerViewModel(
      bridge: ref.read(bridgeProvider),
      player: ref.read(playerControllerProvider),
      database: ref.read(databaseProvider),
      codecProbe: ref.read(codecProbeProvider),
      persistSettings: (store.AppSettings Function(store.AppSettings) change) =>
          ref.read(store.settingsProvider.notifier).update(change),
      settings: ref.read(store.settingsProvider),
      seriesId: 's1',
      episodeId: 's1-e1',
    );
  }

  @override
  void dispose() {
    scopeNode.dispose();
    viewModel.dispose();
    super.dispose();
  }

  /// Stands in for the screen: swaps the drawer tab without unmounting it, so
  /// [PlayerDrawer.didUpdateWidget] runs.
  void switchTo(PlayerDrawerTab next) {
    setState(() => tab = next);
  }

  /// Stands in for a player-snapshot rebuild with the drawer left as it is.
  void rebuild() {
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return PlayerDrawer(
      viewModel: viewModel,
      tab: tab,
      focusScopeNode: scopeNode,
      onSwitchTab: (PlayerDrawerTab next) {
        switchCalls.add(next);
        switchTo(next);
      },
    );
  }
}

Future<void> _pumpDrawer(
  WidgetTester tester,
  TestHarness h,
  PlayerDrawerTab tab,
) {
  return h.pump(tester, _DrawerHost(initialTab: tab));
}

_DrawerHostState _hostState(WidgetTester tester) =>
    tester.state<_DrawerHostState>(find.byType(_DrawerHost));

/// Walks up from the primary focus to the nearest keyed widget, used to pin
/// which control actually holds focus without reaching into drawer internals.
String? _ancestorKeyOf(FocusNode focus) {
  final BuildContext? context = focus.context;
  if (context == null) return null;
  String? found;
  context.visitAncestorElements((Element element) {
    final Key? key = element.widget.key;
    if (key is ValueKey<String> && found == null) {
      found = key.value;
      return false;
    }
    return true;
  });
  return found;
}
