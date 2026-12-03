// SPDX-License-Identifier: GPL-3.0-only
// Phone Search: a native iOS search field over suggestions, history and results.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/bridge.dart';
import '../../../core/haptics.dart';
import '../../../design/mobile/mobile_poster_card.dart';
import '../../../design/theme_tokens.dart';
import '../../../l10n/app_localizations.dart';
import '../../search/search_controller.dart';

/// The Search branch of the phone shell.
///
/// This is the system-keyboard surface: no D-pad pad, no LAN phone-input card.
class MobileSearchScreen extends ConsumerStatefulWidget {
  const MobileSearchScreen({super.key});

  @override
  ConsumerState<MobileSearchScreen> createState() => _MobileSearchScreenState();
}

class _MobileSearchScreenState extends ConsumerState<MobileSearchScreen> {
  static const double _loadMoreThreshold = 400;

  final TextEditingController _text = TextEditingController();
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();

  late final SearchQueryController _controller = ref.read(
    searchControllerProvider.notifier,
  );

  String _lastQuery = '';

  @override
  void initState() {
    super.initState();
    _text.addListener(_onTextChanged);
    _focus.addListener(_onFocusChanged);
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _text.removeListener(_onTextChanged);
    _focus.removeListener(_onFocusChanged);
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onTextChanged() {
    final String value = _text.text;
    if (value == _lastQuery) return;
    _lastQuery = value;
    if (value != ref.read(searchControllerProvider).query) {
      _controller.setQuery(value);
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.maxScrollExtent - position.pixels > _loadMoreThreshold) return;
    final SearchState state = ref.read(searchControllerProvider);
    if (state.loading || state.loadingMore || !state.hasMore) return;
    unawaited(_controller.loadMore());
  }

  /// Deferred check so a short result page still paginates without a drag.
  bool _loadMoreScheduled = false;

  void _scheduleLoadMoreIfNeeded(int index, int count) {
    if (index < count - 3 || _loadMoreScheduled) return;
    _loadMoreScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMoreScheduled = false;
      if (!mounted) return;
      _onScroll();
    });
  }

  /// Puts [term] in the box and searches it immediately (chip / suggestion tap).
  void _submitTerm(String term) {
    AppHaptics.selection();
    _lastQuery = term;
    _text.value = TextEditingValue(
      text: term,
      selection: TextSelection.collapsed(offset: term.length),
    );
    _focus.unfocus();
    unawaited(_controller.submit(query: term));
  }

  void _submitTyped() {
    final String term = _text.text.trim();
    if (term.isEmpty) return;
    AppHaptics.light();
    _focus.unfocus();
    unawaited(_controller.submit());
  }

  void _clearQuery() {
    AppHaptics.selection();
    _lastQuery = '';
    _text.clear();
    _controller.clearQuery();
  }

  void _cancel() {
    _clearQuery();
    _focus.unfocus();
  }

  void _clearHistory() {
    AppHaptics.selection();
    unawaited(_controller.clearRecent());
  }

  void _openDetail(SeriesCardDto card) {
    AppHaptics.light();
    context.push('/detail/${card.id}');
  }

  @override
  Widget build(BuildContext context) {
    final SearchState state = ref.watch(searchControllerProvider);
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final showCancel = _focus.hasFocus || _text.text.isNotEmpty;

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(
                children: <Widget>[
                  Expanded(child: _buildField(tokens, l10n)),
                  if (showCancel)
                    TextButton(
                      key: const ValueKey<String>('mobile-search-cancel'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        foregroundColor: tokens.accent,
                      ),
                      onPressed: _cancel,
                      child: Text(l10n.commonCancel),
                    ),
                ],
              ),
            ),
            Divider(height: 1, thickness: 1, color: tokens.separator),
            Expanded(
              child: RefreshIndicator(
                color: tokens.accent,
                backgroundColor: tokens.bgElevated,
                onRefresh: () => state.hasSubmitted
                    ? _controller.retry()
                    : Future<void>.value(),
                child: _buildBody(context, state, bottomInset: bottomInset),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildField(RedfruitTokens tokens, AppLocalizations l10n) {
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: tokens.bgGrouped,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const SizedBox(width: 10),
          Icon(Icons.search, size: 20, color: tokens.labelTertiary),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              key: const ValueKey<String>('mobile-search-field'),
              controller: _text,
              focusNode: _focus,
              textInputAction: TextInputAction.search,
              textAlignVertical: TextAlignVertical.center,
              cursorColor: tokens.accent,
              style: TextStyle(fontSize: 16, color: tokens.labelPrimary),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: l10n.searchPlaceholder,
                hintStyle: TextStyle(fontSize: 16, color: tokens.labelTertiary),
              ),
              onSubmitted: (_) => _submitTyped(),
            ),
          ),
          if (_text.text.isNotEmpty)
            IconButton(
              key: const ValueKey<String>('mobile-search-clear-query'),
              tooltip: l10n.commonClear,
              onPressed: _clearQuery,
              iconSize: 18,
              icon: Icon(Icons.cancel, color: tokens.labelTertiary),
            )
          else
            const SizedBox(width: 10),
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    SearchState state, {
    required double bottomInset,
  }) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    if (state.loading) {
      return _PullableMessage(
        child: Padding(
          padding: const EdgeInsets.only(top: 72),
          child: Center(child: CircularProgressIndicator(color: tokens.accent)),
        ),
      );
    }

    if (state.error != null) {
      return _PullableMessage(
        child: _SearchNote(
          title: l10n.errorTitle,
          body: state.error.toString(),
          actionLabel: l10n.errorRetry,
          actionKey: const ValueKey<String>('mobile-search-retry'),
          onAction: () => unawaited(_controller.retry()),
        ),
      );
    }

    if (state.hasSubmitted) {
      if (state.results.isEmpty) {
        return _PullableMessage(
          child: _SearchNote(
            title: l10n.searchEmptyTitle,
            body: l10n.searchEmptyBody,
          ),
        );
      }
      return GridView.builder(
        key: const ValueKey<String>('mobile-search-grid'),
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(16, 8, 16, bottomInset + 96),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          childAspectRatio: 0.56,
          crossAxisSpacing: 10,
          mainAxisSpacing: 14,
        ),
        itemCount: state.results.length,
        itemBuilder: (BuildContext context, int index) {
          final SeriesCardDto card = state.results[index];
          _scheduleLoadMoreIfNeeded(index, state.results.length);
          // See MobileDiscoverScreen: the 0.56 cell is slightly shorter than
          // the poster card needs, so let it use the row gap.
          return MobilePosterCard(
            key: ValueKey<String>('mobile-search-card-${card.id}'),
            card: card,
            onTap: () => _openDetail(card),
          );
        },
      );
    }

    final typing =
        state.suggestions.isNotEmpty &&
        state.query.trim().isNotEmpty &&
        state.submittedQuery != state.query;
    if (typing) {
      return _SuggestionList(
        suggestions: state.suggestions,
        onSelect: _submitTerm,
        bottomInset: bottomInset,
      );
    }

    return _RecentSearches(
      recent: state.recent,
      onSelect: _submitTerm,
      onClear: _clearHistory,
      bottomInset: bottomInset,
    );
  }
}

/// Grouped iOS list of autocomplete rows.
class _SuggestionList extends StatelessWidget {
  const _SuggestionList({
    required this.suggestions,
    required this.onSelect,
    required this.bottomInset,
  });

  final List<String> suggestions;
  final ValueChanged<String> onSelect;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return ListView.separated(
      key: const ValueKey<String>('mobile-search-suggestions'),
      physics: const AlwaysScrollableScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.only(bottom: bottomInset + 96),
      itemCount: suggestions.length,
      separatorBuilder: (BuildContext context, int index) =>
          Divider(height: 1, thickness: 1, color: tokens.separator),
      itemBuilder: (BuildContext context, int index) {
        final String term = suggestions[index];
        return Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey<String>('mobile-search-suggestion-$index'),
            onTap: () => onSelect(term),
            child: SizedBox(
              height: 52,
              child: Row(
                children: <Widget>[
                  const SizedBox(width: 16),
                  Icon(Icons.search, size: 18, color: tokens.labelTertiary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      term,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        color: tokens.labelPrimary,
                      ),
                    ),
                  ),
                  Icon(Icons.north_west, size: 16, color: tokens.labelTertiary),
                  const SizedBox(width: 16),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Recent-query chips with an optional trailing clear-history control.
class _RecentSearches extends StatelessWidget {
  const _RecentSearches({
    required this.recent,
    required this.onSelect,
    required this.onClear,
    required this.bottomInset,
  });

  final List<String> recent;
  final ValueChanged<String> onSelect;
  final VoidCallback onClear;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    return ListView(
      key: const ValueKey<String>('mobile-search-recent'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 12, 16, bottomInset + 96),
      children: <Widget>[
        if (recent.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 48),
            child: Text(
              l10n.searchEmptyBody,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: tokens.labelTertiary),
            ),
          )
        else ...<Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  l10n.searchRecent,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: tokens.labelSecondary,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey<String>('mobile-search-clear-history'),
                tooltip: l10n.mobileClearSearchHistory,
                onPressed: onClear,
                iconSize: 20,
                icon: Icon(Icons.delete_outline, color: tokens.labelTertiary),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (int i = 0; i < recent.length; i++)
                _RecentChip(
                  key: ValueKey<String>('mobile-search-recent-$i'),
                  label: recent[i],
                  onTap: () => onSelect(recent[i]),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _RecentChip extends StatelessWidget {
  const _RecentChip({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: tokens.bgGrouped,
        borderRadius: BorderRadius.circular(22),
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14, color: tokens.labelPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

/// A centred note that still scrolls, so pull-to-refresh stays available.
class _PullableMessage extends StatelessWidget {
  const _PullableMessage({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: child,
          ),
        );
      },
    );
  }
}

class _SearchNote extends StatelessWidget {
  const _SearchNote({
    required this.title,
    this.body,
    this.actionLabel,
    this.actionKey,
    this.onAction,
  });

  final String title;
  final String? body;
  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
            if (body != null && body!.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                body!,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
              ),
            ],
            if (onAction != null) ...<Widget>[
              const SizedBox(height: 18),
              SizedBox(
                height: 44,
                child: FilledButton(
                  key: actionKey,
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: tokens.accentOnFill,
                    minimumSize: const Size(44, 44),
                  ),
                  onPressed: onAction,
                  child: Text(actionLabel ?? ''),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
