// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../theme/care_glass.dart';
import 'motion.dart';

/// One tab of [PillBottomNav].
class PillNavItem {
  const PillNavItem(this.icon, this.activeIcon, this.label, {this.key});
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final Key? key;
}

/// Bottom navigation as a floating frosted-glass pill (product owner,
/// 2026-12-04), shared by the Doctor and Peer navigator shells. The shells
/// extend their body under the bar. The glass is solid and has no live
/// blur: a blur under the bar was worked out again for every frame of every
/// scroll and animation. Inactive tabs are icons only; the active tab widens into the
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
    const radius = BorderRadius.all(Radius.circular(height / 2));
    final g = context.glass;
    final page = Theme.of(context).scaffoldBackgroundColor;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: RepaintBoundary(
        child: Container(
          height: height,
          // 5 (not 6) keeps every tab >=48 dp tall inside the 1 dp border.
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
              borderRadius: radius,
              color: g.bar(page.a == 0 ? g.page : page),
              border: Border.all(color: g.navLine)),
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
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                            color: activeFill.withValues(
                                alpha: activeFill.a * open),
                            border: Border.all(
                                color: activeLine.withValues(
                                    alpha: activeLine.a * open)),
                            borderRadius: BorderRadius.circular(24)),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(selected ? item.activeIcon : item.icon,
                                size: selected ? 24 : 25,
                                color: selected ? activeColor : inactiveColor),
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
