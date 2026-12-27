// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/care_colors.dart';
import '../../core/widgets/motion.dart';

const _between = 14.0;

/// Who signs up, on the Welcome screen: two staff badges hanging from one
/// ribbon in Kenyan colours (product owner, 2026-12-26). They hang side by
/// side, or one under the other where that would squeeze them.
class RoleChoice extends StatelessWidget {
  const RoleChoice({super.key, required this.onDoctor, required this.onPeer});
  final VoidCallback onDoctor, onPeer;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final title = _longestTitle(context);
        final half = (box.maxWidth - _between) / 2;
        final room = half - _Badge.sides - _Badge.gap - title.width;
        final pair = room >= title.width * .55;
        // As tall as the longest title at least, so the photos and the
        // sentences of a pair line up.
        final width = pair ? math.min(room, 58.0) : 72.0;
        final photo = Size(
            width, math.max(width * 1.14, pair ? title.height : 0).toDouble());
        final beside = !pair &&
            box.maxWidth - _Badge.sides - _Badge.gap - width >= title.width * 2;
        final doctor = _Badge(
            key: const ValueKey('join-doctor'),
            role: 'Doctor',
            about:
                'Provide clinical consultations, treatment and follow-up care.',
            picture: 'assets/onboarding/doctor.webp',
            color: const Color(0xFF186888),
            tint: const Color(0xFFD5EAF6),
            photo: photo,
            aboutBeside: beside,
            onTap: onDoctor);
        final peer = _Badge(
            key: const ValueKey('join-peer'),
            role: 'Peer Navigator',
            about: 'Offer guidance, support and linkage to care services.',
            picture: 'assets/onboarding/peer.webp',
            color: const Color(0xFF05804F),
            tint: const Color(0xFFD3EEDF),
            photo: photo,
            aboutBeside: beside,
            onTap: onPeer);
        // The ribbon comes from the edges of the screen, outside this box.
        final reach = (MediaQuery.sizeOf(context).width - box.maxWidth) / 2;
        Widget hang(Widget badges) => CustomPaint(
            painter: _Ribbon(pair: pair, reach: reach),
            child: Padding(
                padding: const EdgeInsets.only(top: _Ribbon.drop),
                child: badges));
        if (pair) {
          return hang(IntrinsicHeight(
              child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                Expanded(child: doctor),
                const SizedBox(width: _between),
                Expanded(child: peer),
              ])));
        }
        return Column(
            children: [hang(doctor), const SizedBox(height: 24), hang(peer)]);
      });

  static Size _longestTitle(BuildContext context) {
    final painter = TextPainter(
        text: TextSpan(
            style: DefaultTextStyle.of(context).style,
            children: [_Badge.title(context, 'Peer\nNavigator')]),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context))
      ..layout();
    final size = Size(painter.width.ceilToDouble(), painter.height);
    painter.dispose();
    return size;
  }
}

/// A staff badge: coloured band with the slot, clip and arrow, then the photo
/// beside the role. All of it is one button.
class _Badge extends StatelessWidget {
  const _Badge(
      {super.key,
      required this.role,
      required this.about,
      required this.picture,
      required this.color,
      required this.tint,
      required this.photo,
      required this.aboutBeside,
      required this.onTap});
  final String role, about, picture;
  final Color color, tint;
  final Size photo;

  /// The sentence sits beside the photo, not under it.
  final bool aboutBeside;
  final VoidCallback onTap;

  static const _pad = EdgeInsets.fromLTRB(11, 12, 9, 13);
  static const _shape = BorderRadius.all(Radius.circular(18));
  static const gap = 10.0;
  static final sides = _pad.horizontal + 2; // and the outline

  static TextSpan title(BuildContext context, String role) => TextSpan(
          style: TextStyle(
              fontSize: 16.5,
              height: 1.25,
              letterSpacing: -.2,
              fontWeight: FontWeight.w800,
              color: context.care.navy),
          children: [
            const TextSpan(
                text: 'Register as\n',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
            TextSpan(text: role),
          ]);

  @override
  Widget build(BuildContext context) => Semantics(
      container: true,
      button: true,
      label: 'Register as $role. $about',
      child: Pressable(
          child: Stack(clipBehavior: Clip.none, children: [
        Container(
            decoration: BoxDecoration(
                color: context.care.surface,
                borderRadius: _shape,
                border: Border.all(color: const Color(0xFFDDE5EA)),
                boxShadow: const [
                  BoxShadow(
                      color: Color(0x1F0B1026),
                      blurRadius: 16,
                      offset: Offset(0, 7))
                ]),
            child: ExcludeSemantics(child: _face(context))),
        const Positioned(top: -14, left: 0, right: 0, child: _Clip()),
        // Over the whole face, so touch and keyboard focus show on all of it.
        Positioned.fill(
            child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                    borderRadius: _shape,
                    splashColor: color.withValues(alpha: .10),
                    highlightColor: Colors.transparent,
                    focusColor: color.withValues(alpha: .16),
                    onTap: onTap))),
      ])));

  Widget _face(BuildContext context) {
    final words = Text.rich(title(context, role));
    // The word joiner keeps "follow-up" on one line.
    final sentence = Text(about.replaceAll('-', '-\u2060'),
        style: TextStyle(
            fontSize: 13,
            height: 1.32,
            letterSpacing: 0,
            fontWeight: FontWeight.w500,
            color: context.care.slate));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
          height: 26,
          decoration: BoxDecoration(
              color: color,
              // Inside the outline.
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(17))),
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 10),
          child: const Icon(Icons.arrow_forward_rounded,
              size: 19, color: Colors.white)),
      Padding(
          padding: _pad,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              _photo(),
              const SizedBox(width: gap),
              Expanded(
                  child: aboutBeside
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                              words,
                              const SizedBox(height: 4),
                              sentence
                            ])
                      : words),
            ]),
            if (!aboutBeside) ...[const SizedBox(height: 9), sentence],
          ])),
    ]);
  }

  /// Head and shoulders: larger than the frame, cut off below.
  Widget _photo() {
    final whole = photo.height * 1.27;
    return ClipRRect(
        borderRadius: BorderRadius.circular(photo.width * .2),
        child: Container(
            width: photo.width,
            height: photo.height,
            color: tint,
            padding: EdgeInsets.only(top: photo.height * .075),
            child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: whole,
                child: Image.asset(picture,
                    width: photo.width,
                    height: whole,
                    fit: BoxFit.cover,
                    alignment: Alignment.topCenter,
                    filterQuality: FilterQuality.medium))));
  }
}

/// The metal clip that holds the ribbon and goes through the badge's slot.
class _Clip extends StatelessWidget {
  const _Clip();

  @override
  Widget build(BuildContext context) => Stack(
          alignment: Alignment.bottomCenter,
          clipBehavior: Clip.none,
          children: [
            Container(
                width: 34,
                height: 8,
                decoration: BoxDecoration(
                    color: context.care.screen,
                    borderRadius: BorderRadius.circular(4))),
            Container(
                width: 13,
                height: 29,
                margin: const EdgeInsets.only(bottom: 2),
                decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [
                      Color(0xFFB9C2CA),
                      Color(0xFFF3F6F8),
                      Color(0xFF98A3AD)
                    ]),
                    borderRadius: BorderRadius.circular(5),
                    border:
                        Border.all(color: const Color(0xFF7D8892), width: .8))),
          ]);
}

/// The ribbon above one badge or a [pair]. It hangs lowest at each clip.
class _Ribbon extends CustomPainter {
  const _Ribbon({required this.pair, required this.reach});
  final bool pair;

  /// How far it goes on past both sides of its box.
  final double reach;

  /// From the top of the box to the top of the badges.
  static const drop = 35.0;
  static const _low = 23.0;

  @override
  void paint(Canvas canvas, Size size) {
    final left = -reach - 10, right = size.width + reach + 10;
    final first = pair ? (size.width - _between) / 4 : size.width / 2;
    final last = size.width - first, mid = size.width / 2;
    // On a wide screen it comes from higher up, so it hangs as roundly.
    final high = -7 - math.max(0.0, reach - 18) * .3;
    final bend = high + (_low - high) * .73;
    final path = Path()
      ..moveTo(left, high)
      ..cubicTo(left + (first - left) * .45, bend, left + (first - left) * .67,
          _low, first, _low);
    if (pair) {
      final d = mid - first;
      path
        ..cubicTo(first + d * .44, _low, first + d * .6, 6, mid, 6)
        ..cubicTo(last - d * .6, 6, last - d * .44, _low, last, _low);
    }
    path.cubicTo(right - (right - last) * .67, _low,
        right - (right - last) * .45, bend, right, high);

    void line(double dy, double width, Color color) => canvas.drawPath(
        path.shift(Offset(0, dy)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = color);
    // A soft shadow without a blur, which weak phones paint slowly.
    for (var width = 14.0; width <= 24; width += 2) {
      line(4, width, const Color(0x060B1026));
    }
    line(0, 15, Colors.white);
    line(-5.2, 4.6, const Color(0xFF17181C));
    line(0, 4.6, const Color(0xFFC8202F));
    line(5.2, 4.6, const Color(0xFF0B7A4B));
  }

  @override
  bool shouldRepaint(_Ribbon old) => old.pair != pair || old.reach != reach;
}
