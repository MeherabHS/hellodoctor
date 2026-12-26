// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/widgets/appear.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/tokens.dart';
import '../../../l10n/app_localizations.dart';
import '../modules/afya_module_widgets.dart';
import '../modules/patient_modules.dart';

/// Services tab: a directory of the nine approved modules. Entries and
/// destinations come from [patientModules], the same list the Home grid
/// renders. Grouped under Care, Learn and Support (premium layer S2,
/// 2026-12-22); within a group the rows keep the approved order, and More
/// comes last. The Home grid keeps the approved order.
class PatientServicesPage extends StatelessWidget {
  const PatientServicesPage({super.key, required this.nav});
  final PatientShellNav nav;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final modules = patientModules(context, nav);
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      body: SafeArea(
        // The page slides behind the bar.
        bottom: false,
        child: ListView(
          padding: clearBottomBar(
              context, const EdgeInsets.fromLTRB(20, 16, 20, 24)),
          children: appearAll([
            Text(l10n.navServices,
                style: const TextStyle(
                    fontSize: 24,
                    letterSpacing: -.3,
                    fontWeight: FontWeight.w800,
                    color: PatientTokens.text)),
            const SizedBox(height: 2),
            Text(l10n.servicesDirectorySubtitle,
                style: const TextStyle(
                    fontSize: 13, color: PatientTokens.greetingSub)),
            const SizedBox(height: 16),
            for (final group in [...ServiceGroup.values, null]) ...[
              if (group != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(2, 6, 2, 10),
                  child: Semantics(
                    header: true,
                    child: Text(_heading(l10n, group).toUpperCase(),
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1,
                            color: PatientTokens.primaryDark)),
                  ),
                ),
              for (final m in modules.where((m) => m.group == group))
                AfyaModuleRow(
                    icon: m.icon,
                    color: m.color,
                    background: m.background,
                    title: m.label,
                    subtitle: m.description,
                    onTap: () => m.open(context)),
            ],
          ]),
        ),
      ),
    );
  }

  static String _heading(AppLocalizations l, ServiceGroup g) => switch (g) {
        ServiceGroup.care => l.servicesGroupCare,
        ServiceGroup.learn => l.servicesGroupLearn,
        ServiceGroup.support => l.servicesGroupSupport,
      };
}
