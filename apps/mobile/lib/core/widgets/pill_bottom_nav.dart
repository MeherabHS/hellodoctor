// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../device/light_mode.dart';
import '../theme/care_glass.dart';
import 'glass.dart';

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
/// extend their body under the bar, so page content shows through it
/// blurred. Inactive tabs are icons only; the active tab widens into the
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
    // Without the blur the bar is solid, so text scrolling under it never
    // mixes with the tab names.
    final page = Theme.of(context).scaffoldBackgroundColor;
    final fill = LightMode.on
        ? Color.alphaBlend(g.nav, page.a == 0 ? g.page : page)
        : g.nav;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          enabled: !LightMode.on,
          filter: GlassCard.blur,
          child: Container(
            height: height,
            // 5 (not 6) keeps every tab >=48 dp tall inside the 1 dp border.
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
                borderRadius: radius,
                color: fill,
                border: Border.all(color: g.navLine)),
            child: Row(children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  flex: selected == i ? 5 : 2,
                  child: Tooltip(
                    message: items[i].label,
                    child: Semantics(
                      button: true,
                      selected: selected == i,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          key: items[i].key,
                          borderRadius: BorderRadius.circular(24),
                          onTap: () => onSelected(i),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                                color: selected == i
                                    ? activeFill
                                    : Colors.transparent,
                                border: Border.all(
                                    color: selected == i
                                        ? g.selectedLine
                                        : Colors.transparent),
                                borderRadius: BorderRadius.circular(24)),
                            child: selected == i
                                ? FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(items[i].activeIcon,
                                              size: 24, color: activeColor),
                                          const SizedBox(width: 6),
                                          Text(items[i].label,
                                              maxLines: 1,
                                              textScaler: MediaQuery
                                                      .textScalerOf(context)
                                                  .clamp(maxScaleFactor: 1.2),
                                              style: TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: activeColor)),
                                        ]),
                                  )
                                : Icon(items[i].icon,
                                    size: 25, color: inactiveColor),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
