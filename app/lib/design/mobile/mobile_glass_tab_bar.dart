// SPDX-License-Identifier: GPL-3.0-only
// Floating Liquid Glass tab bar for the phone shell.

import 'package:flutter/material.dart';

import '../../core/haptics.dart';
import '../../l10n/app_localizations.dart';
import '../liquid_glass.dart';
import '../theme_tokens.dart';

/// One primary phone tab: filled icon when active, outlined when idle.
@immutable
class MobileTabSpec {
  const MobileTabSpec({
    required this.keyName,
    required this.icon,
    required this.activeIcon,
    required this.label,
  });

  /// Widget-key suffix, e.g. `home` -> `mobile-tab-home`.
  final String keyName;
  final IconData icon;
  final IconData activeIcon;
  final String Function(AppLocalizations l10n) label;
}

/// The five phone tabs in product order (Home, Discover, Rankings, Library,
/// Search).
final List<MobileTabSpec> mobileTabSpecs = <MobileTabSpec>[
  MobileTabSpec(
    keyName: 'home',
    icon: Icons.play_circle_outline_rounded,
    activeIcon: Icons.play_circle_filled_rounded,
    label: (l10n) => l10n.navHome,
  ),
  MobileTabSpec(
    keyName: 'discover',
    icon: Icons.explore_outlined,
    activeIcon: Icons.explore_rounded,
    label: (l10n) => l10n.navDiscover,
  ),
  MobileTabSpec(
    keyName: 'rankings',
    icon: Icons.local_fire_department_outlined,
    activeIcon: Icons.local_fire_department_rounded,
    label: (l10n) => l10n.navRankings,
  ),
  MobileTabSpec(
    keyName: 'library',
    icon: Icons.collections_bookmark_outlined,
    activeIcon: Icons.collections_bookmark_rounded,
    label: (l10n) => l10n.navLibrary,
  ),
  MobileTabSpec(
    keyName: 'search',
    icon: Icons.search_rounded,
    activeIcon: Icons.search_rounded,
    label: (l10n) => l10n.navSearch,
  ),
];

/// Floating 62 pt glass capsule with five destinations.
///
/// [overVideo] switches the surface to [GlassVariant.clear] and the ink to
/// monochrome white so the bar stays legible over the Home reels.
class MobileGlassTabBar extends StatelessWidget {
  const MobileGlassTabBar({
    super.key,
    required this.currentIndex,
    required this.overVideo,
    required this.onSelect,
  });

  final int currentIndex;
  final bool overVideo;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180);

    final activeColor = overVideo ? Colors.white : tokens.accent;
    final idleColor = overVideo
        ? Colors.white.withValues(alpha: 0.72)
        : tokens.labelSecondary;
    final pillColor = overVideo
        ? Colors.white.withValues(alpha: 0.18)
        : tokens.accent.withValues(alpha: 0.16);

    return LiquidGlassSurface(
      key: const ValueKey<String>('mobile-glass-tab-bar'),
      variant: overVideo ? GlassVariant.clear : GlassVariant.regular,
      borderRadius: const BorderRadius.all(Radius.circular(31)),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: SizedBox(
        height: 62,
        child: Row(
          children: <Widget>[
            for (int index = 0; index < mobileTabSpecs.length; index++)
              Expanded(
                child: _MobileTabButton(
                  spec: mobileTabSpecs[index],
                  active: index == currentIndex,
                  label: mobileTabSpecs[index].label(l10n),
                  activeColor: activeColor,
                  idleColor: idleColor,
                  pillColor: pillColor,
                  duration: duration,
                  onTap: () {
                    AppHaptics.selection();
                    onSelect(index);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _MobileTabButton extends StatelessWidget {
  const _MobileTabButton({
    required this.spec,
    required this.active,
    required this.label,
    required this.activeColor,
    required this.idleColor,
    required this.pillColor,
    required this.duration,
    required this.onTap,
  });

  final MobileTabSpec spec;
  final bool active;
  final String label;
  final Color activeColor;
  final Color idleColor;
  final Color pillColor;
  final Duration duration;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = active ? activeColor : idleColor;
    return Semantics(
      container: true,
      button: true,
      selected: active,
      label: label,
      child: GestureDetector(
        key: ValueKey<String>('mobile-tab-${spec.keyName}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ExcludeSemantics(
          child: Center(
            child: AnimatedContainer(
              duration: duration,
              curve: Curves.easeOut,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: active ? pillColor : Colors.transparent,
                borderRadius: BorderRadius.circular(16),
              ),
              // The capsule is a fixed 62 pt like the system tab bar, so the
              // label honours Dynamic Type only up to 1.3x; beyond that the
              // Column would overflow the glass. System tab bars clamp too.
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.3,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      active ? spec.activeIcon : spec.icon,
                      size: 22,
                      color: color,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        height: 1.0,
                        color: color,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
