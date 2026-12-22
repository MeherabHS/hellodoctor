// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'kenyan_ring.dart';

/// The app's characters, cut out on transparent backgrounds.
abstract final class AfyaCharacter {
  static const girl = 'assets/illustrations/home_hero_girl.webp';
  static const doctor = 'assets/illustrations/doctor_consult_hero.webp';
  static const peer = 'assets/illustrations/peer_navigator_hero.webp';
}

/// A white speech bubble with an icon, its tail pointing down-left to the
/// character it belongs to (the offline banner, empty states). Decorative.
class SpeechBubble extends StatelessWidget {
  const SpeechBubble(
      {super.key,
      required this.icon,
      this.size = 46,
      this.color = PatientTokens.navy});
  final IconData icon;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: SizedBox(
          width: size,
          height: size * 1.16,
          child: CustomPaint(
            painter: const _BubblePainter(),
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox.square(
                  dimension: size,
                  child: Icon(icon, size: size * .5, color: color)),
            ),
          ),
        ),
      );
}

class _BubblePainter extends CustomPainter {
  const _BubblePainter();
  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final bubble = Path()
      ..addOval(Rect.fromCircle(center: Offset(r, r), radius: r))
      ..addPolygon([
        Offset(r * .35, r * 1.6),
        Offset(r * .08, size.height),
        Offset(r * .95, r * 1.9),
      ], true);
    canvas.drawShadow(bubble, const Color(0x400F3D2E), 3, false);
    canvas.drawPath(bubble, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_BubblePainter oldDelegate) => false;
}

/// The picture of an empty list (premium layer M1/R2, 2026-12-22): one of
/// the app's characters in a soft mint disc inside the beadwork ring, with
/// a speech bubble saying what the list holds. Drawn from the app's own
/// artwork; decorative, so screen readers skip it.
class EmptyArt extends StatelessWidget {
  const EmptyArt(
      {super.key,
      required this.character,
      required this.icon,
      this.color = PatientTokens.primaryDark,
      this.size = 150});
  final String character;
  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final disc = size * .72;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: Stack(clipBehavior: Clip.none, children: [
          const Positioned.fill(
              child: CustomPaint(
                  painter: KenyanRingPainter(PatientTokens.ringStrong))),
          Center(
            child: Container(
              width: disc,
              height: disc,
              clipBehavior: Clip.antiAlias,
              decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFFF4FBF8), Color(0xFFD6F0E4)])),
              child: Padding(
                padding: EdgeInsets.only(top: disc * .1),
                child: Image.asset(character,
                    fit: BoxFit.cover,
                    alignment: Alignment.topCenter,
                    filterQuality: FilterQuality.medium,
                    excludeFromSemantics: true),
              ),
            ),
          ),
          Positioned(
              right: size * .02,
              top: size * .04,
              child: SpeechBubble(icon: icon, size: size * .3, color: color)),
        ]),
      ),
    );
  }
}
