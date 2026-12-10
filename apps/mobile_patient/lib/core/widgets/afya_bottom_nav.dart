// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../theme/tokens.dart';

/// Bottom navigation as a floating frosted-glass pill (product owner,
/// 2026-12-04): Home, Services, Messages, Profile. The shell extends its body
/// under the bar, so page content shows through it blurred. Inactive tabs
/// are icons only; the active tab widens into a translucent mint capsule with
/// a filled icon and its label. Every tab keeps its label as the tooltip,
/// which screen readers announce.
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
    final labels = [
      l10n.navHome,
      l10n.navServices,
      l10n.navMessages,
      l10n.navProfile,
    ];
    const radius =
        BorderRadius.all(Radius.circular(PatientTokens.navHeight / 2));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 4, sigmaY: 4),
          child: Container(
            height: PatientTokens.navHeight,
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
                    message: labels[i],
                    child: Semantics(
                      button: true,
                      selected: selected == i,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: () => onSelected(i),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                                color: selected == i
                                    ? PatientTokens.primaryLight
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(24)),
                            child: selected == i
                                ? FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(items[i].$2,
                                              size: 24,
                                              color: PatientTokens.navActive),
                                          const SizedBox(width: 6),
                                          Text(labels[i],
                                              maxLines: 1,
                                              textScaler: MediaQuery
                                                      .textScalerOf(context)
                                                  .clamp(maxScaleFactor: 1.2),
                                              style: const TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w700,
                                                  color:
                                                      PatientTokens.navActive)),
                                        ]),
                                  )
                                : Icon(items[i].$1,
                                    size: 25, color: PatientTokens.navInactive),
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
