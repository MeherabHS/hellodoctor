// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../theme/tokens.dart';

/// How long a risky button is held: the harder the decision is to undo, the
/// longer the hold (product owner, 2026-12-24).
enum HoldTime {
  /// Easily put right: leaving a call, removing the profile photo.
  short(Duration(milliseconds: 800)),

  /// Takes work to put right: cancelling a request, removing a page sent to
  /// the doctor, deleting a reminder, logging out.
  medium(Duration(milliseconds: 1500)),

  /// Cannot be put right in the app: deleting the account, withdrawing
  /// consent.
  long(Duration(milliseconds: 3000));

  const HoldTime(this.duration);
  final Duration duration;
}

/// Acts only when it has been held for [time]. Letting go early, or sliding
/// off it, empties it again.
///
/// The fill is a clock, not decoration, so it keeps its full length when the
/// phone's "remove animations" is on. A screen reader cannot hold: there a
/// double tap acts.
class HoldArea extends StatefulWidget {
  const HoldArea(
      {super.key,
      required this.time,
      required this.label,
      required this.onHeld,
      required this.builder});
  final HoldTime time;

  /// What a screen reader says.
  final String label;
  final VoidCallback onHeld;

  /// Draws the button: [fill] runs from 0 to 1 while it is held, and
  /// [letGoEarly] is true for a moment after a press that was too short.
  final Widget Function(BuildContext context, double fill, bool letGoEarly)
      builder;

  @override
  State<HoldArea> createState() => _HoldAreaState();
}

class _HoldAreaState extends State<HoldArea>
    with SingleTickerProviderStateMixin {
  late final _fill = AnimationController(
      vsync: this,
      duration: widget.time.duration,
      reverseDuration: const Duration(milliseconds: 220),
      // The default runs 20 times faster under "remove animations", which
      // would turn every hold into a tap.
      animationBehavior: AnimationBehavior.preserve)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) _held();
    });
  int? _finger;
  bool _letGoEarly = false;
  Timer? _hint;

  void _held() {
    _finger = null;
    HapticFeedback.mediumImpact();
    // Ready again if the page stays open (a refused or failed request).
    _fill.value = 0;
    widget.onHeld();
  }

  void _press(PointerDownEvent event) {
    if (_finger != null) return;
    _finger = event.pointer;
    _hint?.cancel();
    HapticFeedback.selectionClick();
    setState(() => _letGoEarly = false);
    _fill.forward();
  }

  void _move(PointerMoveEvent event) {
    final size = context.size;
    if (event.pointer != _finger || size == null) return;
    // A thumb drifts during a long hold; only leaving the button counts.
    if (!(Offset.zero & size).inflate(24).contains(event.localPosition)) {
      _release(event);
    }
  }

  void _release(PointerEvent event) {
    if (event.pointer != _finger) return;
    _finger = null;
    _fill.reverse();
    setState(() => _letGoEarly = true);
    _hint = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _letGoEarly = false);
    });
  }

  @override
  void dispose() {
    _hint?.cancel();
    _fill.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
      button: true,
      label: widget.label,
      onTap: widget.onHeld,
      excludeSemantics: true,
      // Eager, so the sheet or page around it cannot take the finger over to
      // scroll or close in the middle of a hold.
      child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            EagerGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                    EagerGestureRecognizer.new, (_) {}),
          },
          child: Listener(
              onPointerDown: _press,
              onPointerMove: _move,
              onPointerUp: _release,
              onPointerCancel: _release,
              child: AnimatedBuilder(
                  animation: _fill,
                  builder: (context, _) =>
                      widget.builder(context, _fill.value, _letGoEarly)))));
}

/// The wide red button of [confirmByHold]: it fills from the left while held.
class HoldToConfirm extends StatelessWidget {
  const HoldToConfirm(
      {super.key,
      required this.label,
      required this.icon,
      required this.time,
      required this.onConfirmed});
  final String label;
  final IconData icon;
  final HoldTime time;
  final VoidCallback onConfirmed;

  @override
  Widget build(BuildContext context) {
    final keepHolding = AppLocalizations.of(context).holdKeepHolding;
    return HoldArea(
        time: time,
        label: label,
        onHeld: onConfirmed,
        builder: (context, fill, letGoEarly) {
          Widget face(Color color) => Center(
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(icon, size: 21, color: color),
                        const SizedBox(width: 10),
                        Text(letGoEarly ? keepHolding : label,
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: color)),
                      ]))));
          return SizedBox(
              height: 56,
              width: double.infinity,
              child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: const ShapeDecoration(
                      shape: StadiumBorder(
                          side: BorderSide(
                              color: PatientTokens.danger, width: 1.4))),
                  child: ClipPath(
                      clipper: const ShapeBorderClipper(shape: StadiumBorder()),
                      child: Stack(fit: StackFit.expand, children: [
                        ColoredBox(
                            color: PatientTokens.dangerLight,
                            child: face(PatientTokens.danger)),
                        // The filled part carries its own white words, so
                        // both halves stay readable.
                        ClipRect(
                            clipper: _FillClipper(fill),
                            child: ColoredBox(
                                color: PatientTokens.danger,
                                child: face(Colors.white))),
                      ]))));
        });
  }
}

class _FillClipper extends CustomClipper<Rect> {
  const _FillClipper(this.part);
  final double part;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * part, size.height);
  @override
  bool shouldReclip(_FillClipper old) => old.part != part;
}

/// Asks before a decision that is hard to take back: what will happen, a
/// button to hold, and a way out. True only when it was held to the end.
Future<bool> confirmByHold(BuildContext context,
        {required String title,
        required String message,
        required String holdLabel,
        required String keepLabel,
        required IconData icon,
        required HoldTime time}) async =>
    await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
            top: false,
            child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  CircleAvatar(
                      radius: 28,
                      backgroundColor: PatientTokens.dangerLight,
                      child: Icon(icon, size: 28, color: PatientTokens.danger)),
                  const SizedBox(height: 14),
                  Text(title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: PatientTokens.navy)),
                  const SizedBox(height: 6),
                  Text(message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 14.5,
                          height: 1.45,
                          color: PatientTokens.ink)),
                  const SizedBox(height: 20),
                  HoldToConfirm(
                      key: const ValueKey('hold-to-confirm'),
                      label: holdLabel,
                      icon: icon,
                      time: time,
                      onConfirmed: () => Navigator.pop(sheet, true)),
                  const SizedBox(height: 6),
                  SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: TextButton(
                          key: const ValueKey('hold-cancel'),
                          onPressed: () => Navigator.pop(sheet, false),
                          child: Text(keepLabel))),
                ])))) ??
    false;
