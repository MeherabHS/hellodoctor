// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../theme/patient_glass.dart';
import 'kenyan_ring.dart';

/// The page behind every Patient screen (premium layer, 2026-12-22): a soft
/// mint field with the Kenyan beadwork ring in the top-right and
/// bottom-left corners, partly off screen, so it shows through the glass
/// cards and tiles. Screens draw on top with see-through backgrounds. Fixed
/// in place and cached: scrolling never repaints it. Decorative: ignored by
/// touch and screen readers.
class FrostBackdrop extends StatelessWidget {
  const FrostBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    return ColoredBox(
      color: g.page,
      child: LayoutBuilder(builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        Widget ring(double size) => IgnorePointer(
              child: ExcludeSemantics(
                child: RepaintBoundary(
                  child: CustomPaint(
                      size: Size.square(size),
                      painter: KenyanRingPainter(g.ring)),
                ),
              ),
            );
        return Stack(children: [
          Positioned(right: -w * .39, top: -w * .31, child: ring(w)),
          Positioned(left: -w * .40, bottom: w * .10, child: ring(w * .83)),
          Positioned.fill(child: child),
        ]);
      }),
    );
  }
}
