// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../theme/tokens.dart';
import 'afya_widgets.dart';
import 'kenyan_ring.dart';
import 'ready_artwork.dart';

/// Shown while a saved session is restored at start-up: the Kenyan ring
/// framing the logo, the name, and a frosted capsule with the progress
/// indicator (same design as the Care app's splash).
class PatientSplash extends StatefulWidget {
  const PatientSplash({super.key});
  @override
  State<PatientSplash> createState() => _PatientSplashState();
}

class _PatientSplashState extends State<PatientSplash> {
  bool _asked = false;

  /// Home comes next: its tiles have their pictures in its first frame.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    unawaited(
        readyArtwork(context, folders: const ['assets/tiles/'], dark: false));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: PatientTokens.frostPage,
      // Scrolls instead of overflowing on a landscape phone or with large
      // text (bug audit B19); centred as before whenever it fits.
      body: Center(
          child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox.square(
                    dimension: 220,
                    child: Stack(alignment: Alignment.center, children: [
                      ExcludeSemantics(
                          child: CustomPaint(
                              size: Size.square(220),
                              painter:
                                  KenyanRingPainter(PatientTokens.ringStrong))),
                      AfyaLogoMark(size: 72),
                    ])),
                const SizedBox(height: 8),
                const Text('AfyaMkononi',
                    style: TextStyle(
                        fontSize: 26,
                        height: 1.1,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                        color: PatientTokens.text)),
                const SizedBox(height: 26),
                // Wraps to a second line on narrow phones or with large text.
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: DecoratedBox(
                        decoration: const ShapeDecoration(
                            color: PatientTokens.capsule,
                            shape: StadiumBorder(
                                side: BorderSide(
                                    color: PatientTokens.capsuleLine))),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 10),
                            child:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: PatientTokens.primaryDark)),
                              const SizedBox(width: 10),
                              Flexible(
                                  child: Text(
                                      AppLocalizations.of(context)
                                          .restoringSession,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: PatientTokens.ink))),
                            ])))),
              ]))));
}
