// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// What the six code boxes show (approved sign-up design, 2026-12-22).
enum OtpLook {
  /// Typing: each digit fills its box with rising green water.
  entering,

  /// The code is with the server.
  checking,

  /// Right code: the water rises to the top and turns success-green.
  success,

  /// Wrong code: red, and the row shakes.
  wrong,

  /// After [wrong]: the water pours out before the boxes clear.
  draining,
}

const _green = Color(0xFF0A7D5F);
const _border = Color(0xFFC9D2CC);
const _ink = Color(0xFF0B3D33);
const _successBorder = Color(0xFF1F7A45);
const _danger = Color(0xFFB42318);

/// Six code boxes over one hidden text field (it takes the keyboard, paste
/// and the phone's one-time-code autofill). [onCompleted] runs when the
/// sixth digit is typed. With the system's "remove animations" setting on,
/// every state shows at once, without waves, shake or pour.
class OtpCodeField extends StatefulWidget {
  const OtpCodeField({
    super.key,
    required this.controller,
    required this.look,
    required this.semanticsLabel,
    this.focusNode,
    this.onChanged,
    this.onCompleted,
  });

  final TextEditingController controller;
  final OtpLook look;
  final String semanticsLabel;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onCompleted;

  @override
  State<OtpCodeField> createState() => _OtpCodeFieldState();
}

class _OtpCodeFieldState extends State<OtpCodeField>
    with TickerProviderStateMixin {
  late final AnimationController _wave = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1600));
  late final AnimationController _shake = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 480));
  late final AnimationController _pop = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900));
  late final FocusNode _focus = widget.focusNode ?? FocusNode();
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _syncWave();
  }

  @override
  void didUpdateWidget(OtpCodeField old) {
    super.didUpdateWidget(old);
    _syncWave();
    if (_still || old.look == widget.look) return;
    if (widget.look == OtpLook.wrong) _shake.forward(from: 0);
    if (widget.look == OtpLook.success) _pop.forward(from: 0);
  }

  /// The wave moves only while some water has a surface to show: never on
  /// an empty or finished row, so an idle screen does no work.
  void _syncWave() {
    final surface = widget.controller.text.isNotEmpty &&
        (widget.look == OtpLook.entering ||
            widget.look == OtpLook.checking ||
            widget.look == OtpLook.wrong);
    if (_still || !surface) {
      if (_wave.isAnimating) _wave.stop();
    } else if (!_wave.isAnimating) {
      _wave.repeat();
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    _shake.dispose();
    _pop.dispose();
    if (widget.focusNode == null) _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final code = widget.controller.text;
    return LayoutBuilder(builder: (context, constraints) {
      const gap = 7.0;
      final box =
          math.min(48.0, (constraints.maxWidth - gap * 5) / 6).floorToDouble();
      return Stack(alignment: Alignment.center, children: [
        AnimatedBuilder(
          animation: Listenable.merge([_shake, _pop, _wave]),
          builder: (context, _) {
            // A damped side-to-side shake.
            final t = _shake.value;
            final dx = _shake.isAnimating
                ? math.sin(t * math.pi * 6) * 9 * (1 - t)
                : 0.0;
            return Transform.translate(
              offset: Offset(dx, 0),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < 6; i++) ...[
                  if (i > 0) const SizedBox(width: gap),
                  Transform.scale(
                    scale: _popScale(i),
                    child: _OtpBox(
                      width: box,
                      digit: i < code.length ? code[i] : '',
                      look: widget.look,
                      caret:
                          widget.look == OtpLook.entering && i == code.length,
                      wave: _wave.value + i * .14,
                      still: _still,
                    ),
                  ),
                ],
              ]),
            );
          },
        ),
        // The real input, invisible, over the boxes: tapping a box focuses it.
        Positioned.fill(
          child: Opacity(
            opacity: 0,
            alwaysIncludeSemantics: true,
            child: Semantics(
              label: widget.semanticsLabel,
              child: TextField(
                key: const ValueKey('otp-input'),
                controller: widget.controller,
                focusNode: _focus,
                autofocus: true,
                readOnly: widget.look != OtpLook.entering,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6),
                ],
                showCursor: false,
                enableInteractiveSelection: false,
                style: const TextStyle(color: Colors.transparent),
                decoration: const InputDecoration.collapsed(hintText: ''),
                onChanged: (value) {
                  setState(_syncWave);
                  widget.onChanged?.call(value);
                  if (value.length == 6) widget.onCompleted?.call();
                },
              ),
            ),
          ),
        ),
      ]);
    });
  }

  /// On success the boxes pop in turn, 70 ms apart.
  double _popScale(int i) {
    if (!_pop.isAnimating) return 1;
    final ms = _pop.value * 900 - i * 70;
    final local = (ms / 420).clamp(0.0, 1.0);
    return 1 + .09 * math.sin(math.pi * local);
  }
}

/// One box: border, the water, the digit and the caret.
class _OtpBox extends StatelessWidget {
  const _OtpBox({
    required this.width,
    required this.digit,
    required this.look,
    required this.caret,
    required this.wave,
    required this.still,
  });

  final double width;
  final String digit;
  final OtpLook look;
  final bool caret, still;
  final double wave;

  @override
  Widget build(BuildContext context) {
    final filled = digit.isNotEmpty;
    final red = look == OtpLook.wrong || look == OtpLook.draining;
    final level = switch (look) {
      OtpLook.draining => 0.0,
      OtpLook.success => filled ? 1.0 : 0.0,
      _ => filled ? .78 : 0.0,
    };
    final water = look == OtpLook.success
        ? const _Water(Color(0xFF2FBF6E), _successBorder)
        : red
            ? const _Water(Color(0xFFE5483D), _danger)
            : const _Water(Color(0xFF1DB98D), _green);
    final border = look == OtpLook.success
        ? _successBorder
        : red
            ? _danger
            : caret || (look == OtpLook.entering && filled)
                ? _green
                : _border;
    final draining = look == OtpLook.draining;
    return AnimatedContainer(
      duration: Duration(milliseconds: still ? 0 : 250),
      width: width,
      height: width * 54 / 44,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .6),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border, width: 1.5),
        boxShadow: caret
            ? const [BoxShadow(color: Color(0x290A7D5F), spreadRadius: 3)]
            : const [],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12.5),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: level),
          duration: Duration(
              milliseconds: still
                  ? 0
                  : draining
                      ? 620
                      : 500),
          curve: draining ? Curves.easeInCubic : Curves.easeOutBack,
          builder: (context, value, _) =>
              Stack(fit: StackFit.expand, children: [
            CustomPaint(
                painter: _WaterPainter(
                    level: value.clamp(0.0, 1.0),
                    water: water,
                    phase: still ? 0 : wave)),
            Center(
              child: Text(digit,
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: value > .45 ? Colors.white : _ink)),
            ),
            if (caret)
              Center(
                child: Container(
                    width: 2,
                    height: 24,
                    decoration: BoxDecoration(
                        color: _green, borderRadius: BorderRadius.circular(1))),
              ),
          ]),
        ),
      ),
    );
  }
}

class _Water {
  const _Water(this.top, this.bottom);
  final Color top, bottom;
}

/// Water up to [level] (0 to 1) with a gentle wave on top; flat when full.
class _WaterPainter extends CustomPainter {
  const _WaterPainter(
      {required this.level, required this.water, required this.phase});
  final double level, phase;
  final _Water water;

  @override
  void paint(Canvas canvas, Size size) {
    if (level <= 0) return;
    final top = size.height * (1 - level);
    final amplitude = level >= .99 ? 0.0 : 3.0;
    final path = Path()..moveTo(0, size.height);
    for (var x = 0.0; x <= size.width; x += 2) {
      final y =
          top + amplitude * math.sin((x / size.width + phase) * 2 * math.pi);
      path.lineTo(x, y);
    }
    path
      ..lineTo(size.width, size.height)
      ..close();
    final paint = Paint()
      ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [water.top, water.bottom]).createShader(Offset.zero & size);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_WaterPainter old) =>
      old.level != level || old.phase != phase || old.water != water;
}
