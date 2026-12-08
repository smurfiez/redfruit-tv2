// SPDX-License-Identifier: GPL-3.0-only
// Search screen: D-pad keyboard + LAN phone input on the left, results right.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../data/settings_store.dart';
import '../../design/theme_tokens.dart';
import '../../design/tv_focus_card.dart';
import '../../l10n/app_localizations.dart';
import 'phone_input_card.dart';
import 'search_controller.dart';
import 'tv_keyboard.dart';

/// Missing l10n key: the autocomplete strip has no dedicated message yet.
const String _suggestionsLabel = 'Suggestions';

/// Upper bound on a poster's decode width. Real cards never approach it, but it
/// keeps an exotic window/density combination from allocating a huge texture.
const int _maxPosterCacheWidth = 640;

/// Five columns match the Discover and Rankings grids at this width: Search was
/// the last 4-column outlier, and the fifth column closes the dead space the
/// walkthrough found to the right of the results. The gap is Ranking's.
const int _resultColumns = 5;
const double _resultGap = 12;

/// Two-column search surface: input on the left, posters on the right.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  static const ValueKey<String> _resultsKey = ValueKey<String>(
    'search-results',
  );

  /// The card that receives focus after a successful submit.
  final FocusNode _firstResult = FocusNode(debugLabel: 'search-first-result');

  final TextEditingController _imeController = TextEditingController();
  late final FocusNode _imeFocusNode;
  bool _imeFocused = false;

  /// Drives result-grid pagination: near the bottom, pull the next page.
  final ScrollController _gridScrollController = ScrollController();

  /// Bumped on every keystroke so a late response never steals focus.
  int _typingEpoch = 0;

  /// True once focus left the input column, e.g. onto a suggestion chip.
  bool _userMovedFocus = false;

  SearchQueryController get _controller =>
      ref.read(searchControllerProvider.notifier);

  @override
  void initState() {
    super.initState();
    _imeFocusNode = FocusNode(
      debugLabel: 'search-ime-field',
      onKeyEvent: _onImeKey,
    )..addListener(_onImeFocusChanged);
    _gridScrollController.addListener(_onGridScroll);
    final String initialQuery = ref.read(searchControllerProvider).query;
    if (initialQuery.isNotEmpty) {
      _imeController.value = TextEditingValue(
        text: initialQuery,
        selection: TextSelection.collapsed(offset: initialQuery.length),
      );
    }
  }

  @override
  void dispose() {
    _imeFocusNode
      ..removeListener(_onImeFocusChanged)
      ..dispose();
    _imeController.dispose();
    _gridScrollController.removeListener(_onGridScroll);
    _gridScrollController.dispose();
    _firstResult.dispose();
    super.dispose();
  }

  void _onImeFocusChanged() {
    if (!mounted) return;
    if (_imeFocused != _imeFocusNode.hasFocus) {
      setState(() => _imeFocused = _imeFocusNode.hasFocus);
    }
  }

  KeyEventResult _onImeKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.space) {
      return KeyEventResult.ignored;
    }
    final RemoteAction? action = remoteActionFor(
      event.logicalKey,
      textInput: true,
    );
    if (action == RemoteAction.activate) {
      if (event.logicalKey == LogicalKeyboardKey.select ||
          event.logicalKey == LogicalKeyboardKey.gameButtonA ||
          ref.read(searchControllerProvider).query.trim().isEmpty) {
        unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (action == RemoteAction.down) {
      return node.focusInDirection(TraversalDirection.down)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (action == RemoteAction.up) {
      return node.focusInDirection(TraversalDirection.up)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (action == RemoteAction.right &&
        _imeController.selection.isCollapsed &&
        _imeController.selection.extentOffset >= _imeController.text.length) {
      return node.focusInDirection(TraversalDirection.right)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (action == RemoteAction.left &&
        _imeController.selection.isCollapsed &&
        _imeController.selection.baseOffset <= 0) {
      return node.focusInDirection(TraversalDirection.left)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  void _onChar(String char) {
    _typingEpoch++;
    _controller.appendChar(char);
  }

  void _onBackspace() {
    _typingEpoch++;
    _controller.backspace();
  }

  void _onClear() {
    _typingEpoch++;
    _controller.clearQuery();
    _resetGridScroll();
  }

  Future<void> _submit({String? query}) async {
    final int epoch = _typingEpoch;
    await _controller.submit(query: query);
    if (!mounted) return;
    _resetGridScroll();
    _focusFirstResult(epoch);
  }

  /// Nears the end of the results: pull the next page (the controller
  /// self-guards while a page is in flight or the end was reached).
  void _onGridScroll() {
    if (!mounted || !_gridScrollController.hasClients) return;
    if (_gridScrollController.position.extentAfter >= 1000) return;
    unawaited(_controller.loadMore());
  }

  void _resetGridScroll() {
    if (_gridScrollController.hasClients) {
      _gridScrollController.jumpTo(0);
    }
  }

  /// Moves focus to the first poster, but never while the user keeps typing and
  /// never after they deliberately focused something else.
  void _focusFirstResult(int epoch) {
    void attempt() {
      if (!mounted) return;
      if (_typingEpoch != epoch || _userMovedFocus) return;
      final SearchState state = ref.read(searchControllerProvider);
      if (state.loading || state.error != null || state.results.isEmpty) return;
      if (_firstResult.context == null) return;
      _firstResult.requestFocus();
    }

    if (_firstResult.context != null) {
      attempt();
      return;
    }
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => attempt())
      ..ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final SearchState state = ref.watch(searchControllerProvider);
    final bool useSystemIme = ref.watch(
      settingsProvider.select((AppSettings s) => s.searchUseSystemIme),
    );

    ref.listen<String>(
      searchControllerProvider.select((SearchState s) => s.query),
      (String? previous, String next) {
        if (_imeController.text != next) {
          _imeController.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          );
        }
      },
    );

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                flex: 38,
                child: _inputColumn(
                  l10n,
                  tokens,
                  state,
                  useSystemIme: useSystemIme,
                ),
              ),
              const SizedBox(width: 20),
              Expanded(flex: 62, child: _resultColumn(l10n, tokens, state)),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Left column
  // ---------------------------------------------------------------------------

  Widget _inputColumn(
    AppLocalizations l10n,
    RedfruitTokens tokens,
    SearchState state, {
    required bool useSystemIme,
  }) {
    return Focus(
      // A passive scope: it exists only to observe whether focus is still in
      // the typing column, so a submit never yanks the remote away from the
      // user mid-edit.
      canRequestFocus: false,
      onFocusChange: (bool hasFocus) => _userMovedFocus = !hasFocus,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _searchBox(l10n, tokens, state, useSystemIme: useSystemIme),
          const SizedBox(height: 14),
          // The pad below is Latin-only, so a Chinese title cannot be typed on
          // the TV at all. The phone page is the intended input path, so it
          // sits directly under the field rather than in the bottom corner it
          // used to occupy behind the keyboard.
          _phoneEntry(l10n, tokens),
          const SizedBox(height: 14),
          if (useSystemIme)
            _PillButton(
              key: const ValueKey<String>('search-ime-submit'),
              label: l10n.navSearch,
              accent: true,
              onSelect: () => unawaited(_submit()),
            )
          else
            TvKeyboard(
              onChar: _onChar,
              onBackspace: _onBackspace,
              onClear: _onClear,
              onSubmit: () => unawaited(_submit()),
            ),
          const Spacer(),
        ],
      ),
    );
  }

  /// Names the phone-input path and shows its QR right above the keyboard.
  ///
  /// The label is deliberately not a focus stop: the QR card under it is the
  /// focus target, so the D-pad never has to step through a dead heading on
  /// its way between the field and the keys.
  Widget _phoneEntry(AppLocalizations l10n, RedfruitTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.qr_code_2_rounded, size: 16, color: tokens.accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                l10n.actionScanToSearch,
                key: const ValueKey<String>('search-phone-label'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: RedfruitTokens.tvLabelMedium,
                  fontWeight: FontWeight.w600,
                  color: tokens.accent,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const PhoneInputCard(),
      ],
    );
  }

  Widget _searchBox(
    AppLocalizations l10n,
    RedfruitTokens tokens,
    SearchState state, {
    required bool useSystemIme,
  }) {
    final bool empty = state.query.isEmpty;
    final bool focused = useSystemIme && _imeFocused;
    return Container(
      height: 56,
      padding: const EdgeInsets.only(left: 16, right: 8),
      decoration: BoxDecoration(
        color: tokens.bgElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: focused ? tokens.focusRim : tokens.separator,
          width: focused ? 2 : 1,
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.search_rounded, size: 20, color: tokens.labelSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: useSystemIme
                ? TextField(
                    key: const ValueKey<String>('search-query'),
                    controller: _imeController,
                    focusNode: _imeFocusNode,
                    autofocus: true,
                    maxLines: 1,
                    textInputAction: TextInputAction.search,
                    cursorColor: tokens.accent,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w500,
                      color: tokens.labelPrimary,
                    ),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                      hintText: l10n.searchPlaceholder,
                      hintStyle: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w500,
                        color: tokens.labelTertiary,
                      ),
                    ),
                    onChanged: (String value) {
                      if (value == ref.read(searchControllerProvider).query) {
                        return;
                      }
                      _typingEpoch++;
                      _controller.setQuery(value);
                    },
                    onEditingComplete: _imeController.clearComposing,
                    onSubmitted: (_) => unawaited(_submit()),
                  )
                : Text(
                    empty ? l10n.searchPlaceholder : state.query,
                    key: const ValueKey<String>('search-query'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w500,
                      color: empty ? tokens.labelTertiary : tokens.labelPrimary,
                    ),
                  ),
          ),
          _PillButton(
            key: const ValueKey<String>('search-clear'),
            icon: Icons.close_rounded,
            onSelect: _onClear,
            circular: true,
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Right column
  // ---------------------------------------------------------------------------

  Widget _resultColumn(
    AppLocalizations l10n,
    RedfruitTokens tokens,
    SearchState state,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _chipStrip(l10n, tokens, state),
        const SizedBox(height: 12),
        Expanded(child: _resultBody(l10n, tokens, state)),
      ],
    );
  }

  Widget _chipStrip(
    AppLocalizations l10n,
    RedfruitTokens tokens,
    SearchState state,
  ) {
    final bool showRecent = state.query.trim().isEmpty;
    final List<String> items = showRecent ? state.recent : state.suggestions;
    final String title = showRecent ? l10n.searchRecent : _suggestionsLabel;
    final String prefix = showRecent ? 'search-recent' : 'search-suggestion';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: RedfruitTokens.tvLabelMedium,
            fontWeight: FontWeight.w500,
            color: tokens.labelTertiary,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 40,
          child: items.isEmpty
              ? const SizedBox.shrink()
              : ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: items.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(width: 8),
                  itemBuilder: (BuildContext context, int index) {
                    final String term = items[index];
                    return _PillButton(
                      key: ValueKey<String>('$prefix-$index'),
                      label: term,
                      accent: !showRecent,
                      onSelect: () {
                        _typingEpoch++;
                        unawaited(_submit(query: term));
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _resultBody(
    AppLocalizations l10n,
    RedfruitTokens tokens,
    SearchState state,
  ) {
    if (state.error != null) {
      return _MessageCard(
        icon: Icons.wifi_off_rounded,
        title: l10n.errorTitle,
        actionKey: const ValueKey<String>('search-retry'),
        actionLabel: l10n.errorRetry,
        onAction: () => unawaited(_controller.retry()),
      );
    }
    if (state.loading) {
      return _MessageCard(
        icon: Icons.search_rounded,
        title: l10n.commonLoading,
        body: null,
      );
    }
    if (state.isEmptyResult) {
      return _MessageCard(
        icon: Icons.search_off_rounded,
        title: l10n.searchEmptyTitle,
        body: l10n.searchEmptyBody,
        actionKey: const ValueKey<String>('search-explore-home'),
        actionLabel: l10n.searchExploreHome,
        onAction: () => context.go('/home'),
      );
    }
    if (state.results.isEmpty) {
      return const SizedBox.shrink();
    }
    return _resultGrid(state.results);
  }

  Widget _resultGrid(List<SeriesCardDto> items) {
    // Rebuilt whenever the full search state changes, including loadingMore,
    // so the trailing progress tile appears and disappears with the fetch.
    final SearchState state = ref.watch(searchControllerProvider);
    final int itemCount = items.length + (state.loadingMore ? 1 : 0);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // The results column is 62 % of the padded window, so it measures
        // ~751 dp at 1280 dp: five columns give ~141 dp cells and ~121 dp
        // cards, the same 2:3 poster ratio one column denser than before.
        final double cellWidth =
            (constraints.maxWidth - _resultGap * (_resultColumns - 1)) /
                _resultColumns;
        // AppleTvFocusCard reserves 10 px on each side for its focus scale.
        final double cardWidth = cellWidth - 20;
        final double cardHeight = cardWidth * 1.5;
        // Decode at the card's on-screen pixel width: the 360 px default is
        // sized for a full-width rail, so this narrower column over-decodes it.
        // Derived from `cardWidth`, so a change in column count still holds.
        final int posterCacheWidth =
            (cardWidth * MediaQuery.devicePixelRatioOf(context))
                .round()
                .clamp(1, _maxPosterCacheWidth)
                .toInt();

        return GridView.builder(
          key: _resultsKey,
          controller: _gridScrollController,
          padding: EdgeInsets.zero,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: _resultColumns,
            crossAxisSpacing: _resultGap,
            mainAxisSpacing: _resultGap,
            mainAxisExtent: cardHeight + 20,
          ),
          itemCount: itemCount,
          itemBuilder: (BuildContext context, int index) {
            if (index >= items.length) {
              return SizedBox(
                key: const ValueKey<String>('search-loading-more'),
                width: cardWidth,
                height: cardHeight,
                child: Center(
                  child: Text(
                    AppLocalizations.of(context).commonLoading,
                    style: TextStyle(
                      fontSize: RedfruitTokens.tvLabelMedium,
                      color: RedfruitTokens.of(context).labelSecondary,
                    ),
                  ),
                ),
              );
            }
            final SeriesCardDto card = items[index];
            return AppleTvFocusCard(
              key: ValueKey<String>('search-result-${card.id}'),
              width: cardWidth,
              height: cardHeight,
              imageUrl: card.coverUrl,
              title: card.title,
              subtitle: card.score,
              badge: card.badge.isEmpty ? null : card.badge,
              cacheWidth: posterCacheWidth,
              focusNode: index == 0 ? _firstResult : null,
              // Two rows before the bottom, pull the next page.
              onFocused: index >= items.length - _resultColumns * 2
                  ? () => unawaited(_controller.loadMore())
                  : null,
              onSelect: () => context.push('/detail/${card.id}'),
            );
          },
        );
      },
    );
  }
}

/// Calm centred state for loading, empty and failure.
class _MessageCard extends StatelessWidget {
  const _MessageCard({
    required this.icon,
    required this.title,
    this.body,
    this.actionKey,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String? body;
  final ValueKey<String>? actionKey;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final String? label = actionLabel;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 34, color: tokens.labelTertiary),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: tokens.labelPrimary,
            ),
          ),
          if (body != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              body!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: RedfruitTokens.tvBodyMedium,
                fontWeight: FontWeight.w400,
                color: tokens.labelSecondary,
              ),
            ),
          ],
          if (label != null && onAction != null) ...<Widget>[
            const SizedBox(height: 16),
            _PillButton(
              key: actionKey,
              label: label,
              accent: true,
              onSelect: onAction!,
            ),
          ],
        ],
      ),
    );
  }
}

/// Focusable pill used for chips, the clear affordance and call-to-actions.
class _PillButton extends StatefulWidget {
  const _PillButton({
    super.key,
    this.label,
    this.icon,
    required this.onSelect,
    this.accent = false,
    this.circular = false,
  });

  final String? label;
  final IconData? icon;
  final VoidCallback onSelect;
  final bool accent;
  final bool circular;

  @override
  State<_PillButton> createState() => _PillButtonState();
}

class _PillButtonState extends State<_PillButton> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final bool disableAnimations = MediaQuery.disableAnimationsOf(context);
    final Color fill = widget.accent ? tokens.accent : tokens.bgElevated;
    final Color foreground = widget.accent
        ? tokens.accentOnFill
        : tokens.labelPrimary;
    final String? label = widget.label;
    final IconData? icon = widget.icon;

    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: () {
          _node.requestFocus();
          widget.onSelect();
        },
        child: AnimatedContainer(
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 140),
          height: 36,
          width: widget.circular && label == null ? 36 : null,
          padding: EdgeInsets.symmetric(horizontal: label == null ? 0 : 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: _focused ? 2 : 1,
            ),
          ),
          child: label != null
              ? Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: RedfruitTokens.tvLabelMedium,
                    fontWeight: FontWeight.w500,
                    color: foreground,
                  ),
                )
              : Icon(icon, size: 18, color: foreground),
        ),
      ),
    );
  }
}
