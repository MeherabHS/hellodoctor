// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';
import '../theme/care_colors.dart';
import 'motion.dart';

/// Presentation pieces for the signed-out and approval screens, measured
/// from the Doctor reference board (panel 1 "Login & Access" and panel 12
/// "Sign Up / Registration"). No behaviour lives here.

/// The AfyaMkononi heart mark.
class AfyaLogoMark extends StatelessWidget {
  const AfyaLogoMark({super.key, this.size = 68});
  final double size;
  @override
  Widget build(BuildContext context) =>
      Image.asset('assets/brand/afya_logo.webp',
          width: size,
          height: size,
          filterQuality: FilterQuality.medium,
          semanticLabel: 'AfyaMkononi');
}

/// Wordmark colour sampled from the board: #001520 at its darkest, drawn as
/// a deep teal in the artwork.
const _wordmark = Color(0xFF0E4A4A);

/// Dark counterparts of this file's own colours (light values unchanged).
extension on CareColors {
  Color get wordmark => pick(_wordmark, CareDark.wordmark);
}

/// Mark, "AfyaMkononi" and the product line. The splash reads
/// "AfyaMkononi Care" (product-owner instruction, 2026-11-13).
class AfyaBrandHeader extends StatelessWidget {
  const AfyaBrandHeader({super.key, this.product = 'Care', this.mark = true});
  final String product;

  /// False when the mark is drawn elsewhere (the splash puts it in the ring).
  final bool mark;
  @override
  Widget build(BuildContext context) =>
      Column(mainAxisSize: MainAxisSize.min, children: [
        if (mark) ...[const AfyaLogoMark(), const SizedBox(height: 4)],
        Text('AfyaMkononi',
            style: TextStyle(
                fontSize: 29,
                height: 1.1,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                color: context.care
                    .pick(context.care.wordmark, CareDark.wordmark))),
        Text(product,
            style: TextStyle(
                fontSize: 21,
                height: 1.25,
                fontWeight: FontWeight.w700,
                color: context.care.navy)),
      ]);
}

/// Rounded field with a leading icon (panel 1) and an optional red required
/// marker after the hint (panel 12).
class AfyaAuthField extends StatelessWidget {
  const AfyaAuthField(
      {super.key,
      required this.controller,
      required this.hint,
      this.icon,
      this.requiredMark = false,
      this.obscure = false,
      this.onToggleObscure,
      this.keyboardType,
      this.autofillHints,
      this.maxLength,
      this.textInputAction,
      this.onSubmitted,
      this.onTap,
      this.semanticLabel});
  final TextEditingController controller;
  final String hint;
  final IconData? icon;
  final bool requiredMark, obscure;
  final VoidCallback? onToggleObscure;
  final TextInputType? keyboardType;
  final Iterable<String>? autofillHints;
  final int? maxLength;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;

  /// Makes this a field that is chosen, not typed (a date): a tap calls this
  /// and the keyboard never opens. A screen reader hears a button named
  /// [semanticLabel] with the chosen text.
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: color, width: width));
    final field = TextField(
        controller: controller,
        readOnly: onTap != null,
        enableInteractiveSelection: onTap == null,
        // Large letters go on to a second line; it cannot be scrolled.
        maxLines: onTap == null ? 1 : null,
        onTap: onTap,
        obscureText: obscure,
        keyboardType: keyboardType,
        autofillHints: autofillHints,
        maxLength: maxLength,
        textInputAction: textInputAction,
        onSubmitted: onSubmitted,
        style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: context.care.fieldText),
        decoration: InputDecoration(
            counterText: '',
            filled: true,
            fillColor: context.care.surface,
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 17),
            prefixIcon: icon == null
                ? null
                : Padding(
                    padding: const EdgeInsets.only(left: 16, right: 12),
                    child: Icon(icon, size: 22, color: context.care.fieldText)),
            prefixIconConstraints: const BoxConstraints(minWidth: 0),
            suffixIcon: onToggleObscure == null
                ? null
                : IconButton(
                    onPressed: onToggleObscure,
                    tooltip: obscure ? 'Show password' : 'Hide password',
                    icon: Icon(
                        obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 22,
                        color: context.care.fieldText)),
            label: requiredMark
                ? Text.rich(TextSpan(text: hint, children: [
                    TextSpan(
                        text: ' *',
                        style: TextStyle(color: context.care.danger))
                  ]))
                : Text(hint),
            floatingLabelBehavior: FloatingLabelBehavior.never,
            labelStyle: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: context.care.slate),
            border: border(context.care.fieldBorder),
            enabledBorder: border(context.care.fieldBorder),
            focusedBorder: border(context.care.primaryInk, 1.5)));
    if (onTap == null) return field;
    return Semantics(
        button: true,
        label: semanticLabel ?? hint,
        value: controller.text,
        hint: controller.text.isEmpty ? hint : null,
        onTap: onTap,
        excludeSemantics: true,
        child: field);
  }
}

/// Full-width green button (panel 1 "Sign In": 54 dp tall, 14 dp radius).
class AfyaPrimaryButton extends StatelessWidget {
  const AfyaPrimaryButton(
      {super.key,
      required this.label,
      required this.onPressed,
      this.busy = false});
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  @override
  Widget build(BuildContext context) => SizedBox(
      width: double.infinity,
      height: 54,
      child: DecoratedBox(
          decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [
                BoxShadow(
                    color: Color(0x3305804F),
                    blurRadius: 10,
                    offset: Offset(0, 4))
              ]),
          child: FilledButton(
              onPressed: busy ? null : onPressed,
              style: FilledButton.styleFrom(
                  backgroundColor: context.care.primary,
                  disabledBackgroundColor:
                      context.care.primaryInk.withValues(alpha: .55),
                  disabledForegroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14))),
              child: busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2))
                  : Text(label,
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)))));
}

/// Pale information band with a shield (panel 1, the 2FA note).
class AfyaSecurityNote extends StatelessWidget {
  const AfyaSecurityNote(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
          color: context.care.noticeBg,
          borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Icon(Icons.verified_user_outlined,
            size: 28, color: context.care.primaryInk),
        const SizedBox(width: 12),
        Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 13.5,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                    color: context.care.slate)))
      ]));
}

/// Inline error under a form.
class AfyaFormError extends StatefulWidget {
  const AfyaFormError(this.message,
      {super.key, this.waitUntil, this.locked = false});
  final String message;

  /// The wait is for too many wrong passwords.
  final bool locked;

  /// The server asked to wait until then: the time left is counted down in
  /// place of [message], in the Patient app's words.
  final DateTime? waitUntil;
  @override
  State<AfyaFormError> createState() => _AfyaFormErrorState();
}

class _AfyaFormErrorState extends State<AfyaFormError> {
  Timer? _tick;

  /// The message takes the place of the button that was tapped, which may be at
  /// the edge of the screen: the page moves up by what is missing of both.
  void _bringIntoView() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final box = context.findRenderObject()! as RenderBox;
        if (!box.hasSize) return; // on a page that lies under another one
        box.showOnScreen(
            rect: Rect.fromLTWH(0, 0, box.size.width, box.size.height + 84));
      });

  int get _left {
    final until = widget.waitUntil;
    if (until == null) return 0;
    final ms = until.difference(DateTime.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  void _count() {
    _tick?.cancel();
    if (_left == 0) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_left == 0) timer.cancel();
      setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    _count();
    _bringIntoView();
  }

  @override
  void didUpdateWidget(AfyaFormError old) {
    super.didUpdateWidget(old);
    if (old.waitUntil != widget.waitUntil) _count();
    if (old.message != widget.message) _bringIntoView();
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = _left;
    return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Text(
            widget.waitUntil == null
                ? widget.message
                : left == 0
                    ? 'Thank you for waiting. You can try again now.'
                    : widget.locked
                        ? 'We paused sign-in for a short while to keep your account safe. '
                            'You can try again in ${waitTime(left)}. '
                            'Can\'t remember your password? Tap "Forgot password?" to set a new one now.'
                        : 'Let\'s take a short break to keep your account safe. '
                            'You can try again in ${waitTime(left)}.',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: context.care.danger, fontWeight: FontWeight.w600)));
  }
}

/// 42 as "0:42", 75 as "1:15", two hours as "2:00:00".
String waitTime(int seconds) {
  String two(int n) => '$n'.padLeft(2, '0');
  return seconds >= 3600
      ? '${seconds ~/ 3600}:${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}'
      : '${seconds ~/ 60}:${two(seconds % 60)}';
}

/// One line of the review checklist (panel 12, third phone).
class AfyaReviewStep {
  const AfyaReviewStep(this.label, {required this.done});
  final String label;
  final bool done;
}

/// "Account Under Review" and its rejected / unavailable variants. Used both
/// right after registration and as the signed-in gate for a doctor whose
/// registration is not verified. Text comes from the caller; this widget
/// decides nothing about status.
class AfyaReviewStatusView extends StatelessWidget {
  const AfyaReviewStatusView(
      {super.key,
      required this.title,
      required this.message,
      required this.steps,
      required this.primaryLabel,
      required this.onPrimary,
      this.icon = Icons.verified_user_outlined,
      this.iconColor,
      this.details = const [],
      this.note,
      this.secondaryLabel,
      this.onSecondary});
  final String title, message, primaryLabel;
  final List<AfyaReviewStep> steps;
  final VoidCallback? onPrimary;
  final IconData icon;
  final Color? iconColor;

  /// Small identifying lines (name, registration number).
  final List<String> details;

  /// The reviewer's note, when the server supplied one.
  final String? note;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) => SafeArea(
      child: Center(
          child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Appear(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon,
                        size: 104, color: iconColor ?? context.care.primaryInk),
                    const SizedBox(height: 14),
                    Text(title,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 25,
                            fontWeight: FontWeight.w800,
                            color: context.care.navy)),
                    const SizedBox(height: 10),
                    Text(message,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 15,
                            height: 1.45,
                            color: context.care.slate)),
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      for (final line in details)
                        Text(line,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: context.care.fieldText))
                    ],
                    if (steps.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                              color: context.care.surface,
                              borderRadius: BorderRadius.circular(14),
                              border:
                                  Border.all(color: context.care.fieldBorder)),
                          child: Column(children: [
                            for (final step in steps)
                              Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 9),
                                  child: Row(children: [
                                    Icon(Icons.check_circle_outline,
                                        size: 22,
                                        color: context.care.primaryInk),
                                    const SizedBox(width: 12),
                                    Expanded(
                                        child: Text(step.label,
                                            style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                                color: context.care.navy))),
                                    Icon(
                                        step.done
                                            ? Icons.check_circle
                                            : Icons.radio_button_unchecked,
                                        size: 22,
                                        color: step.done
                                            ? context.care.primaryInk
                                            : context.care.textSub)
                                  ]))
                          ]))
                    ],
                    if (note != null) ...[
                      const SizedBox(height: 14),
                      Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                              color: context.care.noticeBg,
                              borderRadius: BorderRadius.circular(12)),
                          child: Text(note!,
                              style: TextStyle(
                                  fontSize: 14,
                                  height: 1.4,
                                  color: context.care.fieldText)))
                    ],
                    const SizedBox(height: 24),
                    AfyaPrimaryButton(
                        label: primaryLabel, onPressed: onPrimary),
                    if (secondaryLabel != null)
                      Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: TextButton(
                              onPressed: onSecondary,
                              child: Text(secondaryLabel!)))
                  ]))))));
}

/// Shell for the short signed-out forms (password reset): back bar, logo,
/// centred heading and message, then the form.
class AfyaAuthFormPage extends StatelessWidget {
  const AfyaAuthFormPage(
      {super.key,
      required this.barTitle,
      required this.heading,
      required this.message,
      required this.children,
      this.showBar = true});
  final String barTitle, heading, message;
  final List<Widget> children;
  final bool showBar;
  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: context.care.screen,
      appBar: showBar ? AppBar(title: Text(barTitle)) : null,
      body: SafeArea(
          child: Center(
              child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(28, 8, 28, 28),
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Appear(
                          child: Column(children: [
                        const AfyaLogoMark(size: 62),
                        const SizedBox(height: 10),
                        Text(heading,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 23,
                                fontWeight: FontWeight.w800,
                                color: context.care.navy)),
                        const SizedBox(height: 6),
                        Text(message,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 15,
                                height: 1.4,
                                color: context.care.slate)),
                        const SizedBox(height: 22),
                        ...children
                      ])))))));
}
