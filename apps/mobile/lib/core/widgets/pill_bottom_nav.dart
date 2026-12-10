// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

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
/// extend their body under the bar, so page content shows through it blurred. Inactive tabs are icons only; the
/// active tab widens into a tinted capsule with a filled icon and its label.
/// Every tab keeps its label as the tooltip, which screen readers announce.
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 4, sigmaY: 4),
          child: Container(
            height: height,
            // 5 (not 6) keeps every tab >=48 dp tall inside the 0.5 border.
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
                borderRadius: radius,
                color: Colors.white.withValues(alpha: 0.85),
                border: Border.all(color: const Color(0x14000000), width: 0.5)),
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
