// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../theme/patient_glass.dart';
import '../theme/tokens.dart';

/// Bottom navigation as a floating frosted-glass pill: Home, Services,
/// Messages, Profile (product owner, 2026-12-04). The shell extends its body
/// under the bar. The glass is solid and has no live blur: a blur under
/// the bar was worked out again for every frame. Every tab shows its
/// icon and its label (premium layer, 2026-12-22: labels help first-time and
/// low-literacy users); the active tab's icon sits in a glass capsule and its
/// label turns green. Labels stay the tooltips screen readers announce.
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
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final labels = [
      l10n.navHome,
      l10n.navServices,
      l10n.navMessages,
      l10n.navProfile,
    ];
    const radius =
        BorderRadius.all(Radius.circular(PatientTokens.navHeight / 2));
    // Labels may grow with the phone's text size, but only so far: the bar
    // keeps its height.
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: RepaintBoundary(
        child: Container(
          height: PatientTokens.navHeight,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
              borderRadius: radius,
              color: g.bar(g.page),
              border: Border.all(color: g.navLine)),
          child: Row(children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                child: Tooltip(
                  message: labels[i],
                  child: Semantics(
                    button: true,
                    selected: selected == i,
                    excludeSemantics: true,
                    label: labels[i],
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(22),
                        // The capsule itself answers the tap.
                        splashFactory: NoSplash.splashFactory,
                        highlightColor: Colors.transparent,
                        onTap: () => onSelected(i),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            AnimatedContainer(
                              duration: Duration(milliseconds: still ? 0 : 220),
                              curve: Curves.easeOut,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 2),
                              decoration: BoxDecoration(
                                  color: selected == i
                                      ? g.selected
                                      : Colors.transparent,
                                  border: Border.all(
                                      color: selected == i
                                          ? g.selectedLine
                                          : Colors.transparent),
                                  borderRadius: BorderRadius.circular(999)),
                              child: Transform.scale(
                                  scale: selected == i ? 1.08 : 1,
                                  child: Icon(
                                      selected == i ? items[i].$2 : items[i].$1,
                                      size: 23,
                                      color: selected == i
                                          ? g.selectedText
                                          : g.navText)),
                            ),
                            const SizedBox(height: 2),
                            Text(labels[i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textScaler: scaler,
                                style: TextStyle(
                                    fontSize: 11,
                                    height: 1.2,
                                    fontWeight: selected == i
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: selected == i
                                        ? g.selectedText
                                        : g.navText)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
