// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/care_colors.dart';
import '../theme/care_glass.dart';

/// A button for decisions that cannot be taken back (product owner,
/// 2026-12-24): it fills while it is held and acts only when full. Letting go
/// early empties it again and says to keep holding.
///
/// The fill is feedback, not decoration, so it also plays when animations are
/// off. A screen reader cannot hold: there a double tap acts, on top of the
/// question already asked.
class HoldToConfirm extends StatefulWidget {
  const HoldToConfirm(
      {super.key,
      required this.label,
      required this.onConfirmed,
      this.icon,
      this.danger = false});
  final String label;
  final VoidCallback onConfirmed;
  final IconData? icon;

  /// Red instead of green.
  final bool danger;

  /// The words on the empty button, dark enough to read on its tint in the
  /// Doctor and the Peer theme.
  static Color ink(CareColors care, {required bool danger}) => danger
      ? care.pick(const Color(0xFFB91C1C), CareDark.onDanger)
      : care.pick(const Color(0xFF01693F), CareDark.primaryText);

  /// How long it is held.
  static const hold = Duration(milliseconds: 1200);

  @override
  State<HoldToConfirm> createState() => _HoldToConfirmState();
}

class _HoldToConfirmState extends State<HoldToConfirm>
    with SingleTickerProviderStateMixin {
  late final _fill = AnimationController(
      vsync: this,
      duration: HoldToConfirm.hold,
      reverseDuration: const Duration(milliseconds: 220),
      // The default runs 20 times faster under the phone's "remove
      // animations", which turned the hold into a tap.
      animationBehavior: AnimationBehavior.preserve)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) _confirm();
    });
  bool _letGo = false;

  void _confirm() {
    HapticFeedback.mediumImpact();
    // Ready again if the page stays open (a refused or failed request).
    _fill.value = 0;
    widget.onConfirmed();
  }

  void _press() {
    HapticFeedback.selectionClick();
    setState(() => _letGo = false);
    _fill.forward();
  }

  void _release() {
    if (!mounted || !_fill.isAnimating && _fill.value == 0) return;
    setState(() => _letGo = true);
    _fill.reverse();
  }

  @override
  void dispose() {
    _fill.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final care = context.care;
    final ink = HoldToConfirm.ink(care, danger: widget.danger);
    final full = widget.danger ? care.dangerFill : care.primary;
    final base = widget.danger ? care.roseLight : context.glass.selected;
    Widget face(Color color) => Center(
        child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (widget.icon != null) ...[
                    Icon(widget.icon, size: 21, color: color),
                    const SizedBox(width: 10),
                  ],
                  Text(_letGo ? 'Keep holding until it fills' : widget.label,
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: color)),
                ]))));
    return Semantics(
        button: true,
        label: widget.label,
        onTap: _confirm,
        excludeSemantics: true,
        child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => _press(),
            onTapUp: (_) => _release(),
            onTapCancel: _release,
            child: SizedBox(
                height: 54,
                width: double.infinity,
                child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: ink, width: 1.4)),
                        child: AnimatedBuilder(
                            animation: _fill,
                            builder: (_, __) =>
                                Stack(fit: StackFit.expand, children: [
                                  ColoredBox(color: base, child: face(ink)),
                                  // The filled part, with its own text
                                  // so both stay readable.
                                  ClipRect(
                                      clipper: _FillClipper(_fill.value),
                                      child: ColoredBox(
                                          color: full,
                                          child: face(Colors.white))),
                                ])))))));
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

/// Asks before a decision that cannot be taken back: what happens, a button
/// to hold, and a way out. True only when it was held to the end.
Future<bool> confirmByHold(BuildContext context,
        {required String title,
        required String message,
        required String holdLabel,
        required IconData icon,
        String cancelLabel = 'Cancel',
        bool danger = false}) async =>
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
                      backgroundColor: danger
                          ? sheet.care.roseLight
                          : sheet.care.primaryLight,
                      child: Icon(icon,
                          size: 28,
                          color: danger
                              ? sheet.care.danger
                              : sheet.care.primaryDark)),
                  const SizedBox(height: 14),
                  Text(title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: sheet.care.navy)),
                  const SizedBox(height: 6),
                  Text(message,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 14.5,
                          height: 1.45,
                          color: sheet.care.slate)),
                  const SizedBox(height: 20),
                  HoldToConfirm(
                      key: const ValueKey('hold-to-confirm'),
                      label: holdLabel,
                      icon: icon,
                      danger: danger,
                      onConfirmed: () => Navigator.pop(sheet, true)),
                  const SizedBox(height: 6),
                  SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: TextButton(
                          key: const ValueKey('hold-cancel'),
                          onPressed: () => Navigator.pop(sheet, false),
                          child: Text(cancelLabel))),
                ])))) ??
    false;

/// Signing out also stops call and message alerts on this phone.
Future<void> confirmSignOut(BuildContext context, VoidCallback signOut) async {
  if (await confirmByHold(context,
      title: 'Log out?',
      message:
          'This phone stops getting your call and message alerts until you sign in again.',
      holdLabel: 'Hold to log out',
      icon: Icons.logout,
      cancelLabel: 'Stay signed in')) {
    signOut();
  }
}
