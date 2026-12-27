// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/care_theme.dart';
import '../../core/widgets/motion.dart';
import '../../core/widgets/onboarding_language_switch.dart';
import 'savanna.dart';

/// One thing the app does, with the picture it has there too
/// (`assets/tiles/<icon>.webp`).
typedef WelcomePoint = ({String icon, String title, String text});

/// The whole onboarding of a Doctor or a Peer Navigator: one screen, one
/// button (product owner, 2026-12-26: "straightforward, not like the patient
/// app"). The look is the Patient app's: the sun comes up over the savanna and
/// a colleague comes up from behind the green hill. The words are there from
/// the first frame, and after a second nothing moves any more.
class RoleWelcomePage extends StatelessWidget {
  const RoleWelcomePage(
      {super.key,
      required this.picture,
      required this.title,
      required this.body,
      required this.points,
      required this.button,
      required this.buttonKey,
      required this.onDone});

  /// The colleague, cut out, from the waist up.
  final String picture;
  final String title, body, button;
  final List<WelcomePoint> points;
  final Key buttonKey;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: careOverlayStyle(Brightness.dark),
        child: Scaffold(
          backgroundColor: SavannaColors.hill,
          body: Column(children: [
            // The picture takes the room the words leave. On a small phone, or
            // with large text, the page scrolls and the button stays.
            Expanded(
              child: Stack(children: [
                CustomScrollView(primary: false, slivers: [
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Column(children: [
                      Expanded(
                          child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 210),
                              child: _Scene(picture))),
                      _Column(
                          child: Padding(
                              padding: const EdgeInsets.fromLTRB(24, 2, 24, 20),
                              child: _words(MediaQuery.sizeOf(context).width))),
                    ]),
                  ),
                ]),
                // Words scroll away into the green, not against the button.
                const Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 20,
                  child: IgnorePointer(
                      child: DecoratedBox(
                          decoration: BoxDecoration(
                              gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                        Color(0x000B4F34),
                        SavannaColors.hill
                      ])))),
                ),
              ]),
            ),
            SafeArea(
              top: false,
              minimum: const EdgeInsets.only(bottom: 16),
              child: _Column(
                  child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: _GoldButton(
                          key: buttonKey, label: button, onTap: onDone))),
            ),
          ]),
        ),
      );

  Widget _words(double width) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
              header: true,
              child: Text(title,
                  style: _type((width * .07).clamp(22, 30), 800, Colors.white,
                      height: 1.15, space: -.6))),
          const SizedBox(height: 8),
          Text(body, style: _type(16, 500, SavannaColors.onHill, height: 1.4)),
          for (final point in points) ...[
            const SizedBox(height: 16),
            _Point(point),
          ],
        ],
      );
}

TextStyle _type(double size, int weight, Color color,
        {double? height, double? space}) =>
    TextStyle(
        fontSize: size,
        height: height,
        letterSpacing: space,
        fontWeight: FontWeight.values[weight ~/ 100 - 1],
        fontVariations: [FontVariation('wght', weight.toDouble())],
        color: color);

/// Not wider than reads well on a tablet.
class _Column extends StatelessWidget {
  const _Column({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Center(
      heightFactor: 1,
      child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520), child: child));
}

class _Point extends StatelessWidget {
  const _Point(this.point);
  final WelcomePoint point;
  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Row(children: [
          Container(
            width: 48,
            height: 48,
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
                color: SavannaColors.cream,
                borderRadius: BorderRadius.circular(14)),
            child: Image.asset('assets/tiles/${point.icon}.webp',
                excludeFromSemantics: true),
          ),
          const SizedBox(width: 14),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(point.title,
                  style: _type(16.5, 700, Colors.white, height: 1.25)),
              const SizedBox(height: 1),
              Text(point.text,
                  style: _type(14.5, 500, SavannaColors.onHill, height: 1.35)),
            ]),
          ),
        ]),
      );
}

class _GoldButton extends StatelessWidget {
  const _GoldButton({super.key, required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Pressable(
        child: Material(
          color: SavannaColors.gold,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            splashColor: const Color(0x4DFFFFFF),
            highlightColor: Colors.transparent,
            onTap: onTap,
            child: Semantics(
              button: true,
              child: Container(
                constraints: const BoxConstraints(minHeight: 56),
                alignment: Alignment.center,
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                child: Text(label,
                    textAlign: TextAlign.center,
                    style: _type(17, 800, SavannaColors.ink, height: 1.2)),
              ),
            ),
          ),
        ),
      );
}

/// The sunrise and the colleague, with the language switch in its sky.
class _Scene extends StatefulWidget {
  const _Scene(this.picture);
  final String picture;
  @override
  State<_Scene> createState() => _SceneState();
}

class _SceneState extends State<_Scene> with SingleTickerProviderStateMixin {
  late final _rise = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100));
  late final _sun = CurvedAnimation(
      parent: _rise, curve: const Interval(0, .85, curve: Curves.easeOutCubic));
  Timer? _anyway;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (motionOff(context)) {
      _anyway?.cancel();
      _started = true;
      _rise.value = 1;
    } else if (!_started) {
      _started = true;
      // She waits for her picture, but not for long.
      _anyway = Timer(const Duration(milliseconds: 700), _go);
      unawaited(_whenDrawn());
    }
  }

  /// What a phone draws for the first time takes it much longer. So she is
  /// drawn behind the hill first, and moves when those frames are through.
  Future<void> _whenDrawn() async {
    await precacheImage(AssetImage(widget.picture), context,
        onError: (_, __) {});
    for (var i = 0; i < 3 && mounted; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }
    _go();
  }

  void _go() {
    _anyway?.cancel();
    if (mounted && _rise.isDismissed) _rise.forward();
  }

  @override
  void dispose() {
    _anyway?.cancel();
    _sun.dispose();
    _rise.dispose();
    super.dispose();
  }

  /// Comes up a touch too far and settles.
  static double _settle(double t) {
    final x = ((t - .12) / .7).clamp(0.0, 1.0) - 1;
    return 1 + 1.8 * x * x * x + .8 * x * x;
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Stack(children: [
      Positioned.fill(child: LayoutBuilder(builder: (context, box) {
        final plan = SavannaPlan(box.biggest, clearTop: top + 30);
        return ClipRect(
          child: Stack(children: [
            Positioned.fill(
                child: RepaintBoundary(
                    child: CustomPaint(painter: SavannaPainter(plan, _sun)))),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: plan.tall,
              child: AnimatedBuilder(
                animation: _rise,
                child: RepaintBoundary(
                    child: Image.asset(widget.picture,
                        alignment: Alignment.bottomCenter,
                        filterQuality: FilterQuality.medium,
                        excludeFromSemantics: true)),
                // The crown of her head stays behind the hill at the start.
                builder: (_, child) => Transform.translate(
                    offset: Offset(
                        0, (plan.tall - 10) * (1 - _settle(_rise.value))),
                    child: child),
              ),
            ),
            const Positioned.fill(
                child: RepaintBoundary(
                    child: CustomPaint(painter: FrontHillPainter()))),
          ]),
        );
      })),
      Positioned(
        top: top + 10,
        right: 14,
        width: 96,
        height: 44,
        child: const OnboardingLanguageSwitch(
            fill: SavannaColors.pill,
            active: SavannaColors.gold,
            onActive: SavannaColors.ink,
            text: Colors.white),
      ),
    ]);
  }
}
