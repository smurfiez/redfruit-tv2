// SPDX-License-Identifier: GPL-3.0-only
// Phone shell: IndexedStack branches plus a floating glass tab bar.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/settings_store.dart';
import '../../design/mobile/mobile_glass_tab_bar.dart';
import '../../design/theme_tokens.dart';

/// Tells phone screens (Home especially) which branch is the visible one.
///
/// `StatefulShellRoute.indexedStack` keeps every branch mounted, so a screen
/// cannot infer focus from its own lifecycle; it reads this scope instead.
class MobileActiveBranchScope extends InheritedWidget {
  const MobileActiveBranchScope({
    super.key,
    required this.homeActive,
    required super.child,
  });

  /// Whether branch 0 (Home) is the selected branch.
  final bool homeActive;

  /// `true` for Home; defaults to `true` when there is no shell (single-screen
  /// widget tests and previews).
  static bool isHomeActive(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MobileActiveBranchScope>()
          ?.homeActive ??
      true;

  @override
  bool updateShouldNotify(MobileActiveBranchScope oldWidget) =>
      oldWidget.homeActive != homeActive;
}

/// Shell for the phone router: content fills the screen, the tab bar floats on
/// top of it, and a bottom fade keeps scrolling content legible behind glass.
class MobileAppShell extends ConsumerWidget {
  const MobileAppShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  static const List<AppThemePreset> _lightPresets = <AppThemePreset>[
    AppThemePreset.daylight,
    AppThemePreset.warmPaper,
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final tokens = RedfruitTokens.of(context);
    final index = navigationShell.currentIndex;
    final homeReels = index == 0;
    final lightChrome = _lightPresets.contains(settings.themePreset);

    // Home reels paint their own dark video chrome; catalog tabs follow the
    // preset so status-bar glyphs never vanish.
    final overlay = homeReels || !lightChrome
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay,
      child: MobileActiveBranchScope(
        homeActive: homeReels,
        child: Scaffold(
          backgroundColor: tokens.bgBase,
          body: Stack(
            children: <Widget>[
              Positioned.fill(child: navigationShell),
              if (!homeReels)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: bottomInset,
                  height: 32,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            tokens.bgBase.withValues(alpha: 0.0),
                            tokens.bgBase.withValues(alpha: 0.92),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Padding(
                  padding: EdgeInsets.only(
                    left: 14,
                    right: 14,
                    bottom: bottomInset + 8,
                  ),
                  child: MobileGlassTabBar(
                    currentIndex: index,
                    overVideo: homeReels,
                    onSelect: (int branch) => navigationShell.goBranch(branch),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
