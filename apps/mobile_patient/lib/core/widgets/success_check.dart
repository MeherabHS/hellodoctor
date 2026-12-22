// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import 'kenyan_ring.dart';

/// The app's "done" moment (premium layer A4, 2026-12-22), the same as the
/// email-code screen's: the beadwork ring turns into place around a green
/// disc and the check pops in. Used when a consultation is booked, a
/// reminder is saved and a message is sent. Still (shown finished) when the
/// phone's "remove animations" is on. Decorative: the words beside it say
/// what happened.
class SuccessCheck extends StatefulWidget {
  const SuccessCheck(
      {super.key,
      this.size = 34,
      this.ring = const Color(0xFF1F7A45),
      this.disc = const Color(0xFF1F7A45),
      this.mark = Colors.white});

  /// For a green button: a white ring and disc with a green check.
  const SuccessCheck.onGreen({super.key, this.size = 26})
      : ring = const Color(0xD9FFFFFF),
        disc = Colors.white,
        mark = const Color(0xFF1F7A45);

  final double size;
  final Color ring, disc, mark;

  @override
  State<SuccessCheck> createState() => _SuccessCheckState();
}

class _SuccessCheckState extends State<SuccessCheck>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _c.value = 1;
    } else if (_c.isDismissed) {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: s,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final turn = Curves.easeOutCubic.transform(_c.value);
            final pop = Curves.elasticOut
                .transform(((_c.value - .2) / .8).clamp(0.0, 1.0));
            return Stack(alignment: Alignment.center, children: [
              Transform.rotate(
                angle: -.7 * (1 - turn),
                child: Opacity(
                  opacity: turn,
                  child: CustomPaint(
                      size: Size.square(s),
                      painter: KenyanRingPainter(widget.ring)),
                ),
              ),
              Transform.scale(
                scale: pop,
                child: Container(
                  width: s * .54,
                  height: s * .54,
                  decoration:
                      BoxDecoration(color: widget.disc, shape: BoxShape.circle),
                  child: Icon(Icons.check_rounded,
                      size: s * .36, color: widget.mark),
                ),
              ),
            ]);
          },
        ),
      ),
    );
  }
}
