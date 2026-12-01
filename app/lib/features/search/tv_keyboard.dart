// SPDX-License-Identifier: GPL-3.0-only
// Compact 10-foot D-pad keyboard: A–Z, 0–9, Space, Backspace, Clear, Search.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/focus/remote_key_handler.dart';
import '../../design/theme_tokens.dart';
import '../../l10n/app_localizations.dart';

/// An on-screen alphanumeric keyboard driven entirely by the remote.
///
/// Every key is a real focus target, so D-pad traversal reaches each letter and
/// a `SELECT` press appends exactly one character. Typing in a text field would
/// pop the soft keyboard, which Android TV does not have.
class TvKeyboard extends StatelessWidget {
  const TvKeyboard({
    super.key,
    required this.onChar,
    required this.onBackspace,
    required this.onClear,
    required this.onSubmit,
  });

  /// One printable character was typed.
  final ValueChanged<String> onChar;

  /// The backspace key was pressed.
  final VoidCallback onBackspace;

  /// The clear key was pressed.
  final VoidCallback onClear;

  /// The search key was pressed.
  final VoidCallback onSubmit;

  static const List<String> _letterRows = <String>[
    'ABCDEFG',
    'HIJKLMN',
    'OPQRSTU',
    'VWXYZ',
  ];

  static const String _digits = '0123456789';

  static const double _keyHeight = 40;
  static const double _gap = 6;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final double letterWidth =
            (constraints.maxWidth - _gap * 6) / _letterRows.first.length;
        final double digitWidth =
            (constraints.maxWidth - _gap * 9) / _digits.length;
        final double actionWidth = (constraints.maxWidth - _gap * 3) / 4;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final String row in _letterRows)
              _row(<Widget>[
                for (final String letter in row.split(''))
                  _TvKey(
                    key: ValueKey<String>('search-key-$letter'),
                    label: letter,
                    width: letterWidth,
                    autofocus: letter == 'A',
                    // Caps are only the cap legend: queries are lowercase.
                    onActivate: () => onChar(letter.toLowerCase()),
                  ),
              ], padding: (letterWidth + _gap) * (7 - row.length) / 2),
            const SizedBox(height: _gap),
            _row(<Widget>[
              for (final String digit in _digits.split(''))
                _TvKey(
                  key: ValueKey<String>('search-key-$digit'),
                  label: digit,
                  width: digitWidth,
                  onActivate: () => onChar(digit),
                ),
            ], gap: _gap - 2),
            const SizedBox(height: _gap),
            _row(<Widget>[
              _TvKey(
                key: const ValueKey<String>('search-key-space'),
                label: l10n.searchSpace,
                width: actionWidth,
                onActivate: () => onChar(' '),
              ),
              _TvKey(
                key: const ValueKey<String>('search-key-backspace'),
                label: l10n.searchBackspace,
                width: actionWidth,
                onActivate: onBackspace,
              ),
              _TvKey(
                key: const ValueKey<String>('search-key-clear'),
                label: l10n.commonClear,
                width: actionWidth,
                onActivate: onClear,
              ),
              _TvKey(
                key: const ValueKey<String>('search-key-submit'),
                label: l10n.navSearch,
                width: actionWidth,
                onActivate: onSubmit,
                accent: true,
              ),
            ]),
          ],
        );
      },
    );
  }

  /// Centres a shrinking row (the last letter row has five keys, not seven).
  Widget _row(List<Widget> children, {double padding = 0, double gap = _gap}) {
    final List<Widget> spaced = <Widget>[];
    for (int i = 0; i < children.length; i++) {
      if (i > 0) spaced.add(SizedBox(width: gap));
      spaced.add(children[i]);
    }
    return Padding(
      padding: EdgeInsets.only(left: padding, right: padding, bottom: gap),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: spaced),
    );
  }
}

/// One focusable key: a monochrome cap with a visible focus rim.
class _TvKey extends StatefulWidget {
  const _TvKey({
    super.key,
    required this.label,
    required this.width,
    required this.onActivate,
    this.autofocus = false,
    this.accent = false,
  });

  final String label;
  final double width;
  final VoidCallback onActivate;
  final bool autofocus;
  final bool accent;

  @override
  State<_TvKey> createState() => _TvKeyState();
}

class _TvKeyState extends State<_TvKey> {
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
      widget.onActivate();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final bool disableAnimations = MediaQuery.disableAnimationsOf(context);
    final Color fill = widget.accent ? tokens.accent : tokens.bgElevated;
    final Color foreground = widget.accent
        ? tokens.accentOnFill
        : tokens.labelPrimary;

    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: () {
          _node.requestFocus();
          widget.onActivate();
        },
        child: AnimatedContainer(
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 140),
          width: widget.width,
          height: TvKeyboard._keyHeight,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: _focused ? 2 : 1,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                widget.label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: foreground,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
