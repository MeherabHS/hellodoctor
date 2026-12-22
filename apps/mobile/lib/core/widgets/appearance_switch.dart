// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../l10n/doctor_locale.dart';
import '../theme/care_colors.dart';
import '../theme/care_glass.dart';
import '../theme/care_theme.dart';

/// The line under the Appearance title: what the current choice does.
String appearanceSummary(BuildContext context) {
  final l = doctorL10n(context);
  return switch (CareThemeScope.maybeOf(context)?.choice) {
    CareThemeChoice.light => l.appearanceAlwaysLight,
    CareThemeChoice.dark => l.appearanceAlwaysDark,
    _ => l.appearanceSubtitle,
  };
}

/// Auto | Light | Dark, shaped like the onboarding language switch.
/// Renders nothing until dark mode is enabled for the app.
class AppearanceSwitch extends StatelessWidget {
  const AppearanceSwitch({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = CareThemeScope.maybeOf(context);
    if (!careDarkModeEnabled || controller == null) {
      return const SizedBox.shrink();
    }
    final l = doctorL10n(context);
    final c = context.care;
    Widget side(
        CareThemeChoice choice, String name, Widget Function(Color) label) {
      final selected = controller.choice == choice;
      final g = context.glass;
      final ink = selected ? g.selectedText : c.slate;
      return Semantics(
        button: true,
        selected: selected,
        label: name,
        excludeSemantics: true,
        child: GestureDetector(
          key: ValueKey('appearance-${choice.name}'),
          behavior: HitTestBehavior.opaque,
          onTap: () => controller.choose(choice),
          // 48 dp touch target around a small visible segment.
          child: SizedBox(
            height: 48,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 32,
                constraints: const BoxConstraints(minWidth: 40),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                    color: selected ? g.selected : Colors.transparent,
                    shape: StadiumBorder(
                        side: BorderSide(
                            color: selected
                                ? g.selectedLine
                                : Colors.transparent))),
                child: label(ink),
              ),
            ),
          ),
        ),
      );
    }

    return Semantics(
      container: true,
      label: l.appearanceTitle,
      child: DecoratedBox(
        decoration: ShapeDecoration(
            color: context.glass.capsule,
            shape: StadiumBorder(
                side: BorderSide(color: context.glass.capsuleLine))),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            side(
                CareThemeChoice.auto,
                l.appearanceAutoLabel,
                (ink) => ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 64),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(l.appearanceAuto.toUpperCase(),
                            maxLines: 1,
                            style: TextStyle(
                                fontSize: 11,
                                height: 1,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.4,
                                color: ink)),
                      ),
                    )),
            side(CareThemeChoice.light, l.appearanceLight,
                (ink) => Icon(Icons.light_mode_outlined, size: 18, color: ink)),
            side(CareThemeChoice.dark, l.appearanceDark,
                (ink) => Icon(Icons.dark_mode_outlined, size: 17, color: ink)),
          ]),
        ),
      ),
    );
  }
}
