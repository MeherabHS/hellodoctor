// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../device/frost_guard.dart';
import '../device/light_mode.dart';
import '../theme/care_glass.dart';
import 'motion.dart';
import 'nav_icons.dart';
import 'unread_badge.dart';

/// One tab of [PillBottomNav].
class PillNavItem {
  const PillNavItem(this.icon, this.label, {this.key, this.unread = 0});
  final NavIcon icon;
  final String label;
  final Key? key;

  /// Messages waiting to be read behind this tab.
  final int unread;
}

/// Bottom navigation as a floating frosted-glass pill (product owner,
/// 2026-12-04), shared by the Doctor and Peer navigator shells. The shells
/// extend their body under the bar, and the page shows through its frost.
/// Inactive tabs are icons only; the active tab widens into the
/// glass capsule every selected chip and main action copies (frost design,
/// 2026-12-22). Every tab keeps its label as the tooltip, which screen
/// readers announce.
class PillBottomNav extends StatelessWidget {
  const PillBottomNav({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    required this.activeColor,
    required this.activeFill,
    required this.inactiveColor,
  });
  final List<PillNavItem> items;
  final int selected;
  final ValueChanged<int> onSelected;
  final Color activeColor, activeFill, inactiveColor;

  static const height = 60.0;

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    final page = Theme.of(context).scaffoldBackgroundColor;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: RepaintBoundary(
        child: _Frost(
          solid: g.bar(page.a == 0 ? g.page : page),
          child: Row(children: [
            for (var i = 0; i < items.length; i++)
              _PillTab(
                  item: items[i],
                  selected: selected == i,
                  onTap: () => onSelected(i),
                  activeColor: activeColor,
                  activeFill: activeFill,
                  activeLine: g.selectedLine,
                  inactiveColor: inactiveColor),
          ]),
        ),
      ),
    );
  }
}

/// The frost behind the bottom bar: the page slides behind it and shows
/// through softly (product owner, 2026-12-26). The one live blur in the app.
/// It costs a little on every frame of a scroll, so weak phones, and phones
/// that do not paint it in time ([FrostGuard]), get [solid] glass instead.
class _Frost extends StatelessWidget {
  const _Frost({required this.solid, required this.child});
  final Color solid;
  final Widget child;
  static const _radius =
      BorderRadius.all(Radius.circular(PillBottomNav.height / 2));
  static final _blur = ui.ImageFilter.blur(sigmaX: 7, sigmaY: 7);

  @override
  Widget build(BuildContext context) {
    if (LightMode.on) return _glass(context.glass, false);
    FrostGuard.watch();
    return ValueListenableBuilder(
        valueListenable: FrostGuard.inTime,
        builder: (context, frosted, _) => ClipRRect(
            borderRadius: _radius,
            child: BackdropFilter(
                enabled: frosted,
                filter: _blur,
                child: _glass(context.glass, frosted))));
  }

  Widget _glass(CareGlass g, bool frosted) => Container(
      height: PillBottomNav.height,
      // 5 (not 6) keeps every tab >=48 dp tall inside the 1 dp border.
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
          borderRadius: _radius,
          // Lighter at the top, like the edge of real glass.
          gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: frosted
                  ? [
                      g.frost.withValues(alpha: g.frost.a + .1),
                      g.frost.withValues(alpha: g.frost.a - .06)
                    ]
                  : [solid, solid]),
          border: Border.all(color: frosted ? g.frostLine : g.navLine)),
      child: child);
}

/// A tab that widens while its name slides out beside the icon. The letters
/// keep their size on the way, so nothing is drawn twice.
class _PillTab extends StatelessWidget {
  const _PillTab(
      {required this.item,
      required this.selected,
      required this.onTap,
      required this.activeColor,
      required this.activeFill,
      required this.activeLine,
      required this.inactiveColor});
  final PillNavItem item;
  final bool selected;
  final VoidCallback onTap;
  final Color activeColor, activeFill, activeLine, inactiveColor;

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    final page = Theme.of(context).scaffoldBackgroundColor;
    final rim = g.bar(page.a == 0 ? g.page : page);
    final fill = g.pill(activeFill);
    final name = Row(mainAxisSize: MainAxisSize.min, children: [
      const SizedBox(width: 6),
      Text(item.label,
          maxLines: 1,
          textScaler:
              MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.2),
          style: TextStyle(
              fontSize: 13.5, fontWeight: FontWeight.w700, color: activeColor)),
    ]);
    return TweenAnimationBuilder<double>(
        tween: Tween(end: selected ? 1 : 0),
        duration: Duration(milliseconds: motionOff(context) ? 0 : 220),
        curve: Curves.easeOut,
        builder: (context, open, _) => Expanded(
              flex: 200 + (300 * open).round(),
              child: Tooltip(
                message: item.label,
                child: Semantics(
                  button: true,
                  selected: selected,
                  value: item.unread > 0
                      ? '${item.unread} unread '
                          '${item.unread == 1 ? 'message' : 'messages'}'
                      : null,
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      key: item.key,
                      borderRadius: BorderRadius.circular(24),
                      // The pill itself answers the tap; a grey ripple over
                      // it only made it look dirty while it moved.
                      splashFactory: NoSplash.splashFactory,
                      highlightColor: Colors.transparent,
                      onTap: onTap,
                      child: Container(
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        decoration: BoxDecoration(
                            color: fill.withValues(alpha: fill.a * open),
                            border: Border.all(
                                color: activeLine.withValues(
                                    alpha: activeLine.a * open)),
                            borderRadius: BorderRadius.circular(24)),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Stack(clipBehavior: Clip.none, children: [
                              AfyaNavIcon(item.icon,
                                  selected: selected,
                                  color: inactiveColor,
                                  from: g.iconFrom,
                                  to: g.iconTo,
                                  mark: g.iconMark),
                              // Clear of the name beside a chosen icon.
                              Positioned(
                                  top: -6,
                                  right: -8 + 5 * open,
                                  child: UnreadBadge(item.unread, edge: rim)),
                            ]),
                            // Only the chosen tab shows its name.
                            if (selected)
                              ClipRect(
                                  child: Align(
                                      alignment: Alignment.centerLeft,
                                      widthFactor: open,
                                      child: name)),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ));
  }
}
