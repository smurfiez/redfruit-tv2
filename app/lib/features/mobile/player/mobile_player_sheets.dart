// SPDX-License-Identifier: GPL-3.0-only
// Phone player sheets: the episode grid, the paged comment list and the quick
// playback settings. Every sheet is one `showMobileSheet` so the glass chrome,
// the grabber and the detents stay identical to the rest of the phone UI.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/bridge.dart';
import '../../../core/haptics.dart';
import '../../../core/player/player_controller.dart';
import '../../../data/settings_store.dart' as store;
import '../../../design/mobile/mobile_bottom_sheet.dart';
import '../../../design/theme_tokens.dart';
import '../../../l10n/app_localizations.dart';
import '../../player/player_viewmodel.dart';

/// Which block of the playback sheet the HUD button asked for.
enum MobilePlaybackSection { all, speed, quality }

/// Episodes covered by one range pill (`1–30`, `31–60`, …).
const int mobileEpisodeRangeSize = 30;

/// Grid columns: five thumb-sized cells still fit a 375 pt phone.
const int mobileEpisodeColumns = 5;

// -----------------------------------------------------------------------------
// Episodes
// -----------------------------------------------------------------------------

/// Episode grid with range pills; picking a cell closes the sheet.
Future<void> showMobileEpisodesSheet({
  required BuildContext context,
  required PlayerViewModel viewModel,
}) {
  final l10n = AppLocalizations.of(context);
  return showMobileSheet<void>(
    context: context,
    title: l10n.actionEpisodes,
    initialSize: 0.62,
    minSize: 0.45,
    maxSize: 0.92,
    builder: (BuildContext sheetContext, ScrollController controller) =>
        _EpisodesSheetBody(
          viewModel: viewModel,
          controller: controller,
          onSelect: (int index) {
            Navigator.of(sheetContext).pop();
            unawaited(viewModel.selectEpisode(index));
          },
        ),
  );
}

class _EpisodesSheetBody extends StatefulWidget {
  const _EpisodesSheetBody({
    required this.viewModel,
    required this.controller,
    required this.onSelect,
  });

  final PlayerViewModel viewModel;
  final ScrollController controller;
  final ValueChanged<int> onSelect;

  @override
  State<_EpisodesSheetBody> createState() => _EpisodesSheetBodyState();
}

class _EpisodesSheetBodyState extends State<_EpisodesSheetBody> {
  /// Index of the first episode in the visible range.
  late int _rangeStart;

  @override
  void initState() {
    super.initState();
    final index = widget.viewModel.state.episodeIndex;
    _rangeStart = (index ~/ mobileEpisodeRangeSize) * mobileEpisodeRangeSize;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final state = widget.viewModel.state;
    final episodes = state.episodes;
    if (episodes.isEmpty) {
      return ListView(
        controller: widget.controller,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              l10n.commonEmpty,
              style: TextStyle(fontSize: 15, color: tokens.labelSecondary),
            ),
          ),
        ],
      );
    }

    final ranges = (episodes.length / mobileEpisodeRangeSize).ceil();
    final end = math.min(_rangeStart + mobileEpisodeRangeSize, episodes.length);

    return ListView(
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: <Widget>[
        if (ranges > 1)
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: ranges,
              separatorBuilder: (BuildContext context, int index) =>
                  const SizedBox(width: 8),
              itemBuilder: (BuildContext context, int index) {
                final start = index * mobileEpisodeRangeSize;
                final stop = math.min(
                  start + mobileEpisodeRangeSize,
                  episodes.length,
                );
                final selected = start == _rangeStart;
                return _ChoicePill(
                  key: ValueKey<String>('mobile-player-range-$start'),
                  label: '${start + 1}–$stop',
                  selected: selected,
                  tokens: tokens,
                  onTap: () {
                    AppHaptics.selection();
                    setState(() => _rangeStart = start);
                  },
                );
              },
            ),
          ),
        if (ranges > 1) const SizedBox(height: 14),
        GridView.builder(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: mobileEpisodeColumns,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 1.15,
          ),
          itemCount: end - _rangeStart,
          itemBuilder: (BuildContext context, int offset) {
            final index = _rangeStart + offset;
            final episode = episodes[index];
            return _EpisodeCell(
              key: ValueKey<String>('mobile-player-episode-$index'),
              number: episode.number,
              active: index == state.episodeIndex,
              tokens: tokens,
              onTap: () {
                AppHaptics.selection();
                widget.onSelect(index);
              },
            );
          },
        ),
      ],
    );
  }
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    super.key,
    required this.number,
    required this.active,
    required this.tokens,
    required this.onTap,
  });

  final int number;
  final bool active;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = active ? tokens.accentOnFill : tokens.labelPrimary;
    return Semantics(
      button: true,
      selected: active,
      label: 'Episode $number',
      child: Material(
        color: active ? tokens.accent : tokens.bgGrouped,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Text(
                '$number',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: ink,
                ),
              ),
              const SizedBox(height: 2),
              Icon(
                active ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                size: 12,
                color: active
                    ? ink
                    : tokens.labelTertiary.withValues(alpha: 0.7),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Comments
// -----------------------------------------------------------------------------

/// Paged comments for one episode with infinite scroll and an inline retry.
Future<void> showMobileCommentsSheet({
  required BuildContext context,
  required Bridge bridge,
  required String seriesId,
  required String episodeId,
}) {
  final l10n = AppLocalizations.of(context);
  return showMobileSheet<void>(
    context: context,
    title: l10n.playerComments,
    initialSize: 0.72,
    minSize: 0.45,
    maxSize: 0.92,
    builder: (BuildContext sheetContext, ScrollController controller) =>
        _CommentsSheetBody(
          bridge: bridge,
          seriesId: seriesId,
          episodeId: episodeId,
          controller: controller,
        ),
  );
}

class _CommentsSheetBody extends StatefulWidget {
  const _CommentsSheetBody({
    required this.bridge,
    required this.seriesId,
    required this.episodeId,
    required this.controller,
  });

  final Bridge bridge;
  final String seriesId;
  final String episodeId;
  final ScrollController controller;

  @override
  State<_CommentsSheetBody> createState() => _CommentsSheetBodyState();
}

class _CommentsSheetBodyState extends State<_CommentsSheetBody> {
  /// Fetch the next page once the list is this close to the bottom.
  static const double _loadThreshold = 240;

  final List<CommentDto> _comments = <CommentDto>[];
  String? _cursor;
  bool _atEnd = false;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScroll);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    if (!widget.controller.hasClients) return;
    if (widget.controller.position.extentAfter > _loadThreshold) return;
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loading || _atEnd) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final CommentPageDto page = await widget.bridge.comments(
        seriesId: widget.seriesId,
        episodeId: widget.episodeId,
        cursor: _cursor,
      );
      if (!mounted) return;
      setState(() {
        _comments.addAll(page.comments);
        _cursor = page.nextCursor;
        _atEnd = page.atEnd;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    return ListView.builder(
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      itemCount: _comments.length + (_footerVisible ? 1 : 0),
      itemBuilder: (BuildContext context, int index) {
        if (index >= _comments.length) {
          return _footer(tokens, l10n);
        }
        return _CommentTile(comment: _comments[index], tokens: tokens);
      },
    );
  }

  bool get _footerVisible => _loading || _error != null || _comments.isEmpty;

  Widget _footer(RedfruitTokens tokens, AppLocalizations l10n) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Column(
          children: <Widget>[
            Text(
              l10n.errorTitle,
              style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
            ),
            const SizedBox(height: 10),
            _ChoicePill(
              key: const ValueKey<String>('mobile-player-comments-retry'),
              label: l10n.errorRetry,
              selected: false,
              tokens: tokens,
              onTap: () => unawaited(_load()),
            ),
          ],
        ),
      );
    }
    if (_comments.isEmpty && !_loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Center(
          child: Text(
            l10n.commonEmpty,
            style: TextStyle(fontSize: 15, color: tokens.labelSecondary),
          ),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 24),
      child: Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
    );
  }
}

class _CommentTile extends StatelessWidget {
  const _CommentTile({required this.comment, required this.tokens});

  final CommentDto comment;
  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    final initial = comment.userName.isEmpty ? '?' : comment.userName[0];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          CircleAvatar(
            radius: 16,
            backgroundColor: tokens.bgElevated,
            child: Text(
              initial,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  comment.userName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.labelSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  comment.text,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.35,
                    color: tokens.labelPrimary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.favorite_border_rounded,
                  size: 13,
                  color: tokens.labelTertiary,
                ),
                const SizedBox(width: 3),
                Text(
                  '${comment.likes}',
                  style: TextStyle(fontSize: 12, color: tokens.labelTertiary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Playback settings
// -----------------------------------------------------------------------------

/// Speed, quality, aspect, rotation, danmaku and sleep timer in one sheet.
Future<void> showMobilePlaybackSettingsSheet({
  required BuildContext context,
  required PlayerViewModel viewModel,
  MobilePlaybackSection initialSection = MobilePlaybackSection.all,
}) {
  final l10n = AppLocalizations.of(context);
  return showMobileSheet<void>(
    context: context,
    title: l10n.playerMoreSettings,
    initialSize: 0.82,
    minSize: 0.5,
    maxSize: 0.94,
    builder: (BuildContext sheetContext, ScrollController controller) =>
        _SettingsSheetBody(
          viewModel: viewModel,
          controller: controller,
          initialSection: initialSection,
        ),
  );
}

class _SettingsSheetBody extends ConsumerStatefulWidget {
  const _SettingsSheetBody({
    required this.viewModel,
    required this.controller,
    required this.initialSection,
  });

  final PlayerViewModel viewModel;
  final ScrollController controller;
  final MobilePlaybackSection initialSection;

  @override
  ConsumerState<_SettingsSheetBody> createState() => _SettingsSheetBodyState();
}

class _SettingsSheetBodyState extends ConsumerState<_SettingsSheetBody> {
  static const List<double> _speeds = <double>[0.75, 1.0, 1.25, 1.5, 2.0];
  static const List<int> _qualities = <int>[0, 1080, 720, 480];
  static const List<int> _rotations = <int>[0, 90, 180, 270];
  static const List<int> _lanes = <int>[2, 3, 4, 5, 6];

  final GlobalKey _speedKey = GlobalKey(debugLabel: 'mobile-settings-speed');
  final GlobalKey _qualityKey = GlobalKey(
    debugLabel: 'mobile-settings-quality',
  );

  late SleepTimerOption _sleepTimer = widget.viewModel.state.sleepTimer;

  @override
  void initState() {
    super.initState();
    if (widget.initialSection == MobilePlaybackSection.all) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final key = widget.initialSection == MobilePlaybackSection.speed
          ? _speedKey
          : _qualityKey;
      final target = key.currentContext;
      if (target == null) return;
      unawaited(
        Scrollable.ensureVisible(
          target,
          alignment: 0,
          duration: MediaQuery.maybeDisableAnimationsOf(context) ?? false
              ? Duration.zero
              : const Duration(milliseconds: 180),
        ),
      );
    });
  }

  Future<void> _update(store.AppSettings Function(store.AppSettings) change) =>
      ref.read(store.settingsProvider.notifier).update(change);

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final settings = ref.watch(store.settingsProvider);
    final state = widget.viewModel.state;

    return ListView(
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: <Widget>[
        _Section(
          sectionKey: _speedKey,
          label: l10n.playerSpeed,
          tokens: tokens,
          children: <Widget>[
            _PillWrap(
              children: <Widget>[
                for (final double speed in _speeds)
                  _ChoicePill(
                    key: ValueKey<String>('mobile-player-speed-chip-$speed'),
                    label: '${_rateLabel(speed)}×',
                    selected: (state.speed - speed).abs() < 0.001,
                    tokens: tokens,
                    onTap: () {
                      AppHaptics.selection();
                      unawaited(widget.viewModel.setSpeed(speed));
                    },
                  ),
              ],
            ),
          ],
        ),
        _Section(
          sectionKey: _qualityKey,
          label: l10n.playerQuality,
          tokens: tokens,
          children: <Widget>[
            _PillWrap(
              children: <Widget>[
                for (final int quality in _qualities)
                  _ChoicePill(
                    key: ValueKey<String>(
                      'mobile-player-quality-chip-$quality',
                    ),
                    label: quality == 0 ? 'Auto (0)' : '${quality}p',
                    selected: state.quality == quality,
                    tokens: tokens,
                    onTap: () {
                      AppHaptics.selection();
                      unawaited(widget.viewModel.switchQuality(quality));
                    },
                  ),
              ],
            ),
          ],
        ),
        _Section(
          label: l10n.playerAspect,
          tokens: tokens,
          children: <Widget>[
            _PillWrap(
              children: <Widget>[
                for (final AspectMode mode in AspectMode.values)
                  _ChoicePill(
                    key: ValueKey<String>(
                      'mobile-player-aspect-chip-${mode.name}',
                    ),
                    label: _aspectLabel(mode),
                    selected: state.aspect == mode,
                    tokens: tokens,
                    onTap: () {
                      AppHaptics.selection();
                      unawaited(widget.viewModel.setAspect(mode));
                    },
                  ),
              ],
            ),
          ],
        ),
        _Section(
          label: l10n.playerRotation,
          tokens: tokens,
          children: <Widget>[
            _PillWrap(
              children: <Widget>[
                for (final int degrees in _rotations)
                  _ChoicePill(
                    key: ValueKey<String>(
                      'mobile-player-rotation-chip-$degrees',
                    ),
                    label: '$degrees°',
                    selected: state.rotation == degrees,
                    tokens: tokens,
                    onTap: () {
                      AppHaptics.selection();
                      unawaited(widget.viewModel.rotate(degrees));
                    },
                  ),
              ],
            ),
          ],
        ),
        _Section(
          label: l10n.settingsDanmaku,
          tokens: tokens,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    l10n.playerDanmakuSettings,
                    style: TextStyle(fontSize: 15, color: tokens.labelPrimary),
                  ),
                ),
                Switch(
                  key: const ValueKey<String>('mobile-player-danmaku-toggle'),
                  value: settings.danmakuEnabled,
                  onChanged: (bool enabled) {
                    AppHaptics.selection();
                    unawaited(widget.viewModel.setDanmakuEnabled(enabled));
                  },
                ),
              ],
            ),
            _SettingsSlider(
              sliderKey: const ValueKey<String>(
                'mobile-player-danmaku-opacity',
              ),
              label: l10n.playerDanmakuOpacity,
              value: settings.danmakuOpacity,
              min: 0.3,
              max: 1.0,
              divisions: 7,
              display: '${(settings.danmakuOpacity * 100).round()}%',
              tokens: tokens,
              onChangeEnd: (double value) => _update(
                (store.AppSettings s) => s.copyWith(danmakuOpacity: value),
              ),
            ),
            _SettingsSlider(
              sliderKey: const ValueKey<String>('mobile-player-danmaku-font'),
              label: l10n.playerDanmakuFontScale,
              value: settings.danmakuFontScale,
              min: 0.8,
              max: 1.4,
              divisions: 6,
              display: settings.danmakuFontScale.toStringAsFixed(1),
              tokens: tokens,
              onChangeEnd: (double value) => _update(
                (store.AppSettings s) => s.copyWith(danmakuFontScale: value),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                l10n.playerDanmakuLanes,
                style: TextStyle(fontSize: 15, color: tokens.labelSecondary),
              ),
            ),
            const SizedBox(height: 8),
            _PillWrap(
              children: <Widget>[
                for (final int lanes in _lanes)
                  _ChoicePill(
                    key: ValueKey<String>('mobile-player-lanes-chip-$lanes'),
                    label: '$lanes',
                    selected: settings.danmakuMaxLanes == lanes,
                    tokens: tokens,
                    onTap: () {
                      AppHaptics.selection();
                      unawaited(
                        _update(
                          (store.AppSettings s) =>
                              s.copyWith(danmakuMaxLanes: lanes),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ],
        ),
        _Section(
          label: l10n.playerSleepTimer,
          tokens: tokens,
          children: <Widget>[
            _PillWrap(
              children: <Widget>[
                for (final SleepTimerOption option in SleepTimerOption.values)
                  _ChoicePill(
                    key: ValueKey<String>(
                      'mobile-player-sleep-chip-${option.name}',
                    ),
                    label: _sleepLabel(option, l10n),
                    selected: _sleepTimer == option,
                    tokens: tokens,
                    onTap: () {
                      AppHaptics.selection();
                      setState(() => _sleepTimer = option);
                      unawaited(widget.viewModel.setSleepTimer(option));
                    },
                  ),
              ],
            ),
          ],
        ),
        if (defaultTargetPlatform != TargetPlatform.iOS) ...<Widget>[
          _Section(
            label: l10n.settingsPlayerBackend,
            tokens: tokens,
            children: <Widget>[
              _PillWrap(
                children: <Widget>[
                  for (final PlayerBackend backend in PlayerBackend.values)
                    _ChoicePill(
                      key: ValueKey<String>(
                        'mobile-player-backend-chip-${backend.name}',
                      ),
                      label: _backendLabel(l10n, backend),
                      selected: settings.playerBackend == backend,
                      tokens: tokens,
                      onTap: () {
                        AppHaptics.selection();
                        unawaited(widget.viewModel.setPlayerBackend(backend));
                      },
                    ),
                ],
              ),
            ],
          ),
          _Section(
            label: l10n.settingsDecodeMode,
            tokens: tokens,
            children: <Widget>[
              _PillWrap(
                children: <Widget>[
                  for (final DecodeMode mode in DecodeMode.values)
                    _ChoicePill(
                      key: ValueKey<String>(
                        'mobile-player-decode-chip-${mode.name}',
                      ),
                      label: _decodeLabel(l10n, mode),
                      selected: settings.decodeMode == mode,
                      tokens: tokens,
                      onTap: () {
                        AppHaptics.selection();
                        unawaited(widget.viewModel.setDecodeMode(mode));
                      },
                    ),
                ],
              ),
              if (state.snapshot.decoderName != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '${l10n.playerActiveDecoder}: ${state.snapshot.decoderName}',
                    key: const ValueKey<String>('mobile-player-active-decoder'),
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.labelSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  static String _backendLabel(AppLocalizations l10n, PlayerBackend backend) =>
      switch (backend) {
        PlayerBackend.exo => l10n.playerBackendExo,
        PlayerBackend.mpv => l10n.playerBackendMpv,
      };

  static String _decodeLabel(AppLocalizations l10n, DecodeMode mode) =>
      switch (mode) {
        DecodeMode.auto => l10n.decodeModeAuto,
        DecodeMode.hardware => l10n.decodeModeHardware,
        DecodeMode.software => l10n.decodeModeSoftware,
      };

  static String _rateLabel(double rate) =>
      rate == rate.roundToDouble() ? rate.toStringAsFixed(1) : rate.toString();

  static String _aspectLabel(AspectMode mode) => switch (mode) {
    AspectMode.fit => 'Fit',
    AspectMode.zoom => 'Zoom',
    AspectMode.fill => 'Fill',
  };

  static String _sleepLabel(SleepTimerOption option, AppLocalizations l10n) =>
      switch (option) {
        SleepTimerOption.off => l10n.playerSleepOff,
        SleepTimerOption.minutes15 => '15m',
        SleepTimerOption.minutes30 => '30m',
        SleepTimerOption.minutes60 => '60m',
        SleepTimerOption.endOfEpisode => 'End of Ep',
      };
}

class _Section extends StatelessWidget {
  const _Section({
    required this.label,
    required this.tokens,
    required this.children,
    this.sectionKey,
  });

  final String label;
  final RedfruitTokens tokens;
  final List<Widget> children;
  final Key? sectionKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: sectionKey,
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: tokens.labelSecondary,
            ),
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}

class _PillWrap extends StatelessWidget {
  const _PillWrap({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: 8, runSpacing: 8, children: children);
}

class _ChoicePill extends StatelessWidget {
  const _ChoicePill({
    super.key,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? tokens.accent : tokens.bgGrouped,
        borderRadius: BorderRadius.circular(22),
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: selected ? tokens.accentOnFill : tokens.labelPrimary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Slider that only commits on release so a drag never writes preferences on
/// every pixel.
class _SettingsSlider extends StatefulWidget {
  const _SettingsSlider({
    required this.sliderKey,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.tokens,
    required this.onChangeEnd,
  });

  final Key sliderKey;
  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String display;
  final RedfruitTokens tokens;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_SettingsSlider> createState() => _SettingsSliderState();
}

class _SettingsSliderState extends State<_SettingsSlider> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final value = (_dragging ?? widget.value).clamp(widget.min, widget.max);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 15,
                    color: widget.tokens.labelSecondary,
                  ),
                ),
              ),
              Text(
                widget.display,
                style: TextStyle(
                  fontSize: 13,
                  color: widget.tokens.labelTertiary,
                ),
              ),
            ],
          ),
          Slider(
            key: widget.sliderKey,
            value: value,
            min: widget.min,
            max: widget.max,
            divisions: widget.divisions,
            activeColor: widget.tokens.accent,
            onChanged: (double next) => setState(() => _dragging = next),
            onChangeEnd: (double next) {
              setState(() => _dragging = null);
              widget.onChangeEnd(next);
            },
          ),
        ],
      ),
    );
  }
}
