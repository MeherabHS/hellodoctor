// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../theme/patient_glass.dart';
import '../theme/tokens.dart';

/// Bottom navigation as a floating frosted-glass pill: Home, Services,
/// Messages, Profile (product owner, 2026-12-04). The shell extends its body
/// under the bar. The glass is solid and has no live blur: a blur under
/// the bar was worked out again for every frame. It moves like the doctors' bar
/// in the Care app (product owner, 2026-12-25): the other tabs are icons only,
/// and the chosen one widens into the glass capsule with its name. Every tab
/// keeps its name as the tooltip, which screen readers announce.
class PatientBottomNav extends StatelessWidget {
  const PatientBottomNav(
      {super.key, required this.selected, required this.onSelected});
  final int selected;
  final ValueChanged<int> onSelected;
  static const items = <(IconData, IconData)>[
    (Icons.home_outlined, Icons.home_rounded),
    (Icons.medical_services_outlined, Icons.medical_services_rounded),
    (Icons.forum_outlined, Icons.forum_rounded),
    (Icons.account_circle_outlined, Icons.account_circle_rounded),
  ];
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final g = context.glass;
    final labels = [
      l10n.navHome,
      l10n.navServices,
      l10n.navMessages,
      l10n.navProfile,
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: RepaintBoundary(
        child: Container(
          height: PatientTokens.navHeight,
          // 5 (not 6) keeps every tab >=48 dp tall inside the 1 dp border.
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(
                  Radius.circular(PatientTokens.navHeight / 2)),
              color: g.bar(g.page),
              border: Border.all(color: g.navLine)),
          child: Row(children: [
            for (var i = 0; i < items.length; i++)
              _PillTab(
                  icon: items[i].$1,
                  activeIcon: items[i].$2,
                  label: labels[i],
                  selected: selected == i,
                  onTap: () => onSelected(i)),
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
      {required this.icon,
      required this.activeIcon,
      required this.label,
      required this.selected,
      required this.onTap});
  final IconData icon, activeIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final name = Row(mainAxisSize: MainAxisSize.min, children: [
      const SizedBox(width: 6),
      Text(label,
          maxLines: 1,
          textScaler:
              MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.2),
          style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: g.selectedText)),
    ]);
    return TweenAnimationBuilder<double>(
        tween: Tween(end: selected ? 1 : 0),
        duration: Duration(milliseconds: still ? 0 : 220),
        curve: Curves.easeOut,
        builder: (context, open, _) => Expanded(
              flex: 200 + (300 * open).round(),
              child: Tooltip(
                message: label,
                child: Semantics(
                  button: true,
                  selected: selected,
                  excludeSemantics: true,
                  label: label,
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(24),
                      // The pill itself answers the tap.
                      splashFactory: NoSplash.splashFactory,
                      highlightColor: Colors.transparent,
                      onTap: onTap,
                      child: Container(
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                            color: g.selected
                                .withValues(alpha: g.selected.a * open),
                            border: Border.all(
                                color: g.selectedLine.withValues(
                                    alpha: g.selectedLine.a * open)),
                            borderRadius: BorderRadius.circular(24)),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(selected ? activeIcon : icon,
                                size: selected ? 24 : 25,
                                color: selected ? g.selectedText : g.navText),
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
