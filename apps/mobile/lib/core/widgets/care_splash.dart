// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import '../../l10n/app_localizations.dart';
import 'package:flutter/material.dart';

import '../theme/care_glass.dart';
import 'afya_auth_widgets.dart';
import 'kenyan_ring.dart';
import 'ready_artwork.dart';

/// Shown while a saved session is restored at start-up: the Kenyan ring
/// framing the logo, the wordmark, and a frosted capsule with the progress
/// indicator. Follows the Appearance setting (light or dark).
class CareSplash extends StatefulWidget {
  const CareSplash({super.key, this.restoring = true});

  /// False while something other than the session is awaited: no words then.
  final bool restoring;

  @override
  State<CareSplash> createState() => _CareSplashState();
}

class _CareSplashState extends State<CareSplash> {
  bool _asked = false;

  /// Home comes next: its pictures are there in its first frame.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    unawaited(
        readyArtwork(context, folders: const ['assets/tiles/'], dark: false));
  }

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    return Scaffold(
        backgroundColor: g.page,
        body: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox.square(
              dimension: 220,
              child: Stack(alignment: Alignment.center, children: [
                ExcludeSemantics(
                    child: CustomPaint(
                        size: const Size.square(220),
                        painter: KenyanRingPainter(g.ringStrong))),
                const AfyaLogoMark(),
              ])),
          const SizedBox(height: 8),
          const AfyaBrandHeader(mark: false),
          const SizedBox(height: 26),
          // Wraps to a second line on narrow phones or with large text.
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: DecoratedBox(
                  decoration: ShapeDecoration(
                      color: g.capsule,
                      shape: StadiumBorder(
                          side: BorderSide(color: g.capsuleLine))),
                  child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: g.selectedText)),
                        if (widget.restoring) const SizedBox(width: 10),
                        if (widget.restoring)
                          Flexible(
                              // In the app's language (bug audit Care L13);
                              // English where no translations are loaded.
                              child: Text(
                                  Localizations.of<AppLocalizations>(
                                              context, AppLocalizations)
                                          ?.splashRestoring ??
                                      'Restoring your secure session…',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: g.body))),
                      ])))),
        ])));
  }
}
