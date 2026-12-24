// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../../core/device/device_settings.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/afya_widgets.dart';
import '../../../core/widgets/appear.dart';
import '../../../core/widgets/glass.dart';
import '../../../l10n/app_localizations.dart';

/// Profile, Accessibility: what Android can do for someone who finds the
/// screen hard to read, hard to tell apart by colour, or tiring to watch.
/// Each card opens Android's own setting; it then works in this app and in
/// every other one (product owner, 2026-12-24).
class AccessibilityPage extends StatelessWidget {
  const AccessibilityPage({super.key});

  Future<void> _open(BuildContext context, {bool colours = false}) async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = AppLocalizations.of(context).a11yOpenFailed;
    if (await DeviceSettings.openAccessibility(colours: colours)) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(failed)));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.a11yTitle)),
      body: ListView(
// Clear of Android's own buttons.
        padding: EdgeInsets.fromLTRB(
            20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom),
        children: appearAll([
          Text(l.a11yIntro,
              style: const TextStyle(
                  fontSize: 14, height: 1.45, color: PatientTokens.ink)),
          const SizedBox(height: 16),
          _SettingCard(
              key: const ValueKey('a11y-read-aloud'),
              icon: Icons.record_voice_over_rounded,
              color: PatientTokens.tileBlue,
              background: PatientTokens.tileBlueBg,
              title: l.a11yReadTitle,
              body: l.a11yReadBody,
              note: l.a11yReadPrivacy,
              onTap: () => _open(context)),
          _SettingCard(
              key: const ValueKey('a11y-colours'),
              icon: Icons.palette_rounded,
              color: PatientTokens.tilePurple,
              background: PatientTokens.tilePurpleBg,
              title: l.a11yColoursTitle,
              body: l.a11yColoursBody,
              onTap: () => _open(context, colours: true)),
          _SettingCard(
              key: const ValueKey('a11y-movement'),
              icon: Icons.motion_photos_off_rounded,
              color: PatientTokens.tileAmber,
              background: PatientTokens.tileAmberBg,
              title: l.a11yMovementTitle,
              body: l.a11yMovementBody,
              onTap: () => _open(context)),
        ]),
      ),
    );
  }
}

class _SettingCard extends StatelessWidget {
  const _SettingCard(
      {super.key,
      required this.icon,
      required this.color,
      required this.background,
      required this.title,
      required this.body,
      required this.onTap,
      this.note});
  final IconData icon;
  final Color color, background;
  final String title, body;
  final String? note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: GlassCard(
          onTap: onTap,
          padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            AfyaIconTile(
                icon: icon, color: color, background: background, size: 44),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: PatientTokens.text)),
                    const SizedBox(height: 4),
                    Text(body,
                        style: const TextStyle(
                            fontSize: 13.5,
                            height: 1.45,
                            color: PatientTokens.ink)),
                    if (note != null) ...[
                      const SizedBox(height: 8),
                      Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.headphones_rounded,
                                size: 17, color: PatientTokens.primaryDark),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(note!,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      height: 1.35,
                                      fontWeight: FontWeight.w700,
                                      color: PatientTokens.primaryDark)),
                            ),
                          ]),
                    ],
                    const SizedBox(height: 10),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(
                        child: Text(
                            AppLocalizations.of(context).a11yOpenSettings,
                            style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: PatientTokens.primaryDark)),
                      ),
                      const SizedBox(width: 5),
                      const Icon(Icons.open_in_new_rounded,
                          size: 16, color: PatientTokens.primaryDark),
                    ]),
                  ]),
            ),
          ]),
        ),
      );
}
