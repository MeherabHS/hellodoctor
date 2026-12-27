// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../device/device_settings.dart';
import '../device/frost_guard.dart';
import '../theme/patient_glass.dart';
import '../theme/tokens.dart';
import 'nav_icons.dart';
import 'unread_badge.dart';

/// Bottom navigation as a floating frosted-glass pill: Home, Services,
/// Messages, Profile (product owner, 2026-12-04). The shell extends its body
/// under the bar, and the page shows through its frost. It moves like the doctors' bar
/// in the Care app (product owner, 2026-12-25): the other tabs are icons only,
/// and the chosen one widens into the glass capsule with its name. Every tab
/// keeps its name as the tooltip, which screen readers announce.
class PatientBottomNav extends StatelessWidget {
  const PatientBottomNav(
      {super.key,
      required this.selected,
      required this.onSelected,
      this.unread = 0});
  final int selected;

  /// Messages waiting to be read, on the Messages tab.
  final int unread;
  final ValueChanged<int> onSelected;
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
        child: _Frost(
          solid: g.bar(g.page),
          child: Row(children: [
            for (final (i, icon) in NavIcon.values.indexed)
              _PillTab(
                  icon: icon,
                  label: labels[i],
                  selected: selected == i,
                  unread: icon == NavIcon.messages ? unread : 0,
                  onTap: () => onSelected(i)),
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
      BorderRadius.all(Radius.circular(PatientTokens.navHeight / 2));
  static final _blur = ui.ImageFilter.blur(sigmaX: 7, sigmaY: 7);

  @override
  Widget build(BuildContext context) {
    if (DeviceSettings.weakPhone.value) return _glass(context.glass, false);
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

  Widget _glass(PatientGlass g, bool frosted) => Container(
      height: PatientTokens.navHeight,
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
      {required this.icon,
      required this.label,
      required this.selected,
      required this.unread,
      required this.onTap});
  final NavIcon icon;
  final String label;
  final bool selected;
  final int unread;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    final fill = g.pill(g.selected);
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
                  value: unread > 0
                      ? AppLocalizations.of(context).unreadMessages(unread)
                      : null,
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
                            color: fill.withValues(alpha: fill.a * open),
                            border: Border.all(
                                color: g.selectedLine.withValues(
                                    alpha: g.selectedLine.a * open)),
                            borderRadius: BorderRadius.circular(24)),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Stack(clipBehavior: Clip.none, children: [
                              AfyaNavIcon(icon,
                                  selected: selected,
                                  // Dark enough for whatever slides behind.
                                  color: PatientTokens.text,
                                  from: g.iconFrom,
                                  to: g.iconTo),
                              // Clear of the name beside a chosen icon.
                              Positioned(
                                  top: -6,
                                  right: -8 + 5 * open,
                                  child:
                                      UnreadBadge(unread, edge: g.bar(g.page))),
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
