// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'glass.dart';
import 'kenyan_ring.dart';
import '../utils/initials.dart';

/// The AfyaMkononi heart-and-figures mark from the reference image, redrawn
/// as clean vector shapes and rendered to a 512 px transparent PNG (the
/// reference's own mark is only about 65 px wide). Shape proportions are
/// matched by eye to the reference; it is a recreation, not source artwork.
class AfyaLogoMark extends StatelessWidget {
  const AfyaLogoMark({super.key, this.size = 52});
  final double size;
  @override
  Widget build(BuildContext context) => Image.asset(
        'assets/brand/afya_logo.webp',
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
      );
}

/// Logo mark and "AfyaMkononi" wordmark on one line. It scales down to fit
/// whatever width it is given, so it never overflows a narrow header.
class AfyaBrandLockup extends StatelessWidget {
  const AfyaBrandLockup(
      {super.key, this.markSize = 32, this.color = PatientTokens.brandTeal});
  final double markSize;
  final Color color;
  @override
  Widget build(BuildContext context) => FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          AfyaLogoMark(size: markSize),
          const SizedBox(width: 8),
          Text('AfyaMkononi',
              maxLines: 1,
              style: TextStyle(
                  fontSize: markSize * .56,
                  fontWeight: FontWeight.w800,
                  color: color)),
        ]),
      );
}

/// Dark-green circle with the user's initials (reference panel 1, top right).
class AfyaInitialsAvatar extends StatelessWidget {
  const AfyaInitialsAvatar({super.key, required this.name, this.size = 36});
  final String? name;
  final double size;

  static String initialsOf(String? name) {
    final words = initialWords(name);
    if (words.isEmpty) return '';
    final first = words.first.characters.first;
    final second = words.length > 1
        ? words.last.characters.first
        : (words.first.characters.length > 1
            ? words.first.characters.elementAt(1)
            : '');
    return (first + second).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final initials = initialsOf(name);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
          color: PatientTokens.avatarGreen, shape: BoxShape.circle),
      child: initials.isEmpty
          ? Icon(Icons.person, color: Colors.white, size: size * .55)
          : Text(initials,
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                  color: Colors.white,
                  fontSize: size * .36,
                  fontWeight: FontWeight.w700,
                  letterSpacing: .2)),
    );
  }
}

/// Tinted circular icon tile used by service cards and list rows.
class AfyaIconTile extends StatelessWidget {
  const AfyaIconTile(
      {super.key,
      required this.icon,
      required this.color,
      required this.background,
      this.size = 50,
      this.iconSize,
      this.square = false});
  final IconData icon;
  final Color color, background;
  final double size;
  final double? iconSize;

  /// A rounded square (list rows) instead of a circle (tiles).
  final bool square;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          // Softly graded: lighter at the top-left (premium layer).
          gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color.lerp(background, Colors.white, .55)!, background]),
          shape: square ? BoxShape.rectangle : BoxShape.circle,
          borderRadius: square ? BorderRadius.circular(size * .3) : null,
        ),
        child: Icon(icon, color: color, size: iconSize ?? size * .62),
      );
}

/// One of the app's own 3D pictures: `assets/tiles/<name>.webp`, drawn by
/// docs/design/tile-icons. They all have the same visual size. Decorative.
class AfyaTileArt extends StatelessWidget {
  const AfyaTileArt(this.name, {super.key, required this.size});
  final String name;
  final double size;
  @override
  Widget build(BuildContext context) => Image.asset('assets/tiles/$name.webp',
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      excludeFromSemantics: true);
}

enum AfyaTileLook {
  /// The picture over the name.
  small,

  /// Two places wide: the name beside a larger picture.
  wide,

  /// Wide and in full colour, for what matters most.
  feature,
}

/// One tile of the Home grid (Design 2, product owner, 2026-12-26). The grid
/// gives every tile its size; see [heightFor].
class AfyaServiceTile extends StatelessWidget {
  const AfyaServiceTile(
      {super.key,
      required this.art,
      required this.tint,
      required this.label,
      required this.width,
      required this.iconSize,
      required this.onTap,
      this.look = AfyaTileLook.small,
      this.subtitle,
      this.enabled = true,
      this.badge});

  /// The picture's name, see [AfyaTileArt].
  final String art;

  /// The tile's soft colour, or the full colour of a feature.
  final Color tint;
  final String label;

  /// One short line under a feature's name; left out when the text is large.
  final String? subtitle;
  final double width;

  /// The picture's size on a small tile, the same all over the grid.
  final double iconSize;
  final AfyaTileLook look;
  final VoidCallback onTap;

  /// A disabled tile is drawn in greys (offline design); it still receives
  /// the tap so the caller can explain why.
  final bool enabled;

  /// Small pill under the label, e.g. "Available offline".
  final String? badge;

  /// [minIcon] is what a small picture had before; [restIcon] is its size
  /// where the page scrolls anyway.
  static const minIcon = 52.0, restIcon = 66.0, maxIcon = 78.0;
  static const _top = 7.0, _gap = 3.0, _end = 8.0, _side = 5.0;

  static bool _large(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(10) > 13.5;

  /// Lines a small tile's name may take: more when the system text is very
  /// large, so it is never cut off.
  static int _lines(BuildContext context) => _large(context) ? 5 : 3;

  static const _labelStyle = TextStyle(
      fontSize: 13,
      height: 1.22,
      fontWeight: FontWeight.w700,
      color: PatientTokens.ink);

  /// Everything on a small tile but its picture, for the longest of [labels]
  /// on tiles [width] wide.
  static double restFor(
      BuildContext context, Iterable<String> labels, double width) {
    var tallest = 0.0;
    for (final label in labels) {
      final text = TextPainter(
          text: TextSpan(
              text: label,
              style: DefaultTextStyle.of(context).style.merge(_labelStyle)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: _lines(context))
        ..layout(maxWidth: width - 2 * _side);
      if (text.height > tallest) tallest = text.height;
      text.dispose();
    }
    return _top + _gap + tallest.ceilToDouble() + _end;
  }

  /// The room a [badge] takes under the label.
  static double badgeHeight(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(11) * 1.5 + 10;

  static const _grey = ColorFilter.matrix([
    .2126, .7152, .0722, 0, 0, //
    .2126, .7152, .0722, 0, 0, //
    .2126, .7152, .0722, 0, 0, //
    0, 0, 0, .5, 0,
  ]);

  Widget _picture(double size) {
    final picture = AfyaTileArt(art, size: size);
    return enabled
        ? picture
        : ColorFiltered(colorFilter: _grey, child: picture);
  }

  @override
  Widget build(BuildContext context) {
    final feature = look == AfyaTileLook.feature && enabled;
    return GlassCard(
        padding: EdgeInsets.zero,
        // The offline design: available tiles tinted green, others grey.
        tint: badge != null
            ? const Color(0xA6EAF8F0)
            : enabled
                ? Color.lerp(Colors.white, tint, .42)!.withValues(alpha: .92)
                : const Color(0x8CF4F6F7),
        fill: feature
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [tint, Color.lerp(tint, Colors.black, .30)!])
            : null,
        onTap: onTap,
        // With very large system text the name needs the whole width, so it
        // goes under the picture on the wide tiles too.
        child: look == AfyaTileLook.small || _large(context)
            ? _small(context, feature)
            : LayoutBuilder(
                builder: (context, c) => _wide(context, c.maxHeight, feature)));
  }

  Widget _small(BuildContext context, bool feature) => Padding(
      padding: const EdgeInsets.fromLTRB(_side, _top, _side, _end),
      child: Column(children: [
        _picture(iconSize),
        const SizedBox(height: _gap),
        // Up to three lines, never splitting a word: longer Swahili labels
        // and large system text shrink to fit.
        Expanded(
            child: Center(
                child: AfyaFitText(
                    look == AfyaTileLook.small
                        ? label
                        : label.replaceAll('\n', ' '),
                    maxLines: _lines(context),
                    maxWidth: width - 2 * _side,
                    style: feature
                        ? _labelStyle.copyWith(color: Colors.white)
                        : enabled
                            ? _labelStyle
                            : _labelStyle.copyWith(
                                color: PatientTokens.hint)))),
        if (badge != null) _Badge(badge!),
      ]));

  Widget _wide(BuildContext context, double height, bool feature) {
    final picture = math.min(height - 14, width * .37);
    final room = width - 16 - picture - 8;
    final ink = !enabled
        ? PatientTokens.hint
        : feature
            ? Colors.white
            : PatientTokens.ink;
    final under = feature ? subtitle : null;
    // As many lines as the tile holds at full size, before the name shrinks.
    final line = MediaQuery.textScalerOf(context).scale(16) * 1.2;
    final lines =
        ((height - 12 - (under == null ? 0 : line * 1.6)) / line).floor();
    return Stack(children: [
      if (feature)
        Positioned.fill(
            child: ClipRRect(
                borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
                child: Stack(clipBehavior: Clip.none, children: [
                  Positioned(
                      right: -height * .22,
                      top: -height * .25,
                      child: const _FaintRing()),
                ]))),
      Positioned(
          right: 6, top: 0, bottom: 0, child: Center(child: _picture(picture))),
      Positioned(
          left: 16,
          top: 0,
          bottom: 0,
          width: room,
          child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                    child: AfyaFitText(label.replaceAll('\n', ' '),
                        maxLines: math.max(2, lines),
                        maxWidth: room,
                        textAlign: TextAlign.start,
                        style: TextStyle(
                            fontSize: 16,
                            height: 1.2,
                            fontWeight: FontWeight.w800,
                            color: ink))),
                if (under != null) ...[
                  const SizedBox(height: 4),
                  Text(under,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13,
                          height: 1.25,
                          fontWeight: FontWeight.w600,
                          color: ink)),
                ],
              ])),
    ]);
  }
}

class _FaintRing extends StatelessWidget {
  const _FaintRing();
  @override
  Widget build(BuildContext context) => const IgnorePointer(
      child: ExcludeSemantics(
          child: RepaintBoundary(
              child: CustomPaint(
                  size: Size.square(180),
                  painter: KenyanRingPainter(Color(0x17FFFFFF))))));
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => SizedBox(
      height: AfyaServiceTile.badgeHeight(context) - 2,
      child: Center(
          child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(
                      color: const Color(0xFFCDEEDB),
                      borderRadius: BorderRadius.circular(12)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.download_done_rounded,
                        size: 13, color: PatientTokens.primaryDark),
                    const SizedBox(width: 3),
                    Text(text,
                        maxLines: 1,
                        style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: PatientTokens.primaryDark)),
                  ])))));
}

/// Back-arrow title bar used by pushed screens (reference panels 2-8, 11).
class AfyaBackHeader extends StatelessWidget {
  const AfyaBackHeader(this.title, {super.key, this.actions = const []});
  final String title;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
        child: Row(children: [
          IconButton(
              onPressed: () => Navigator.maybePop(context),
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              icon: const Icon(Icons.arrow_back_rounded,
                  size: 22, color: PatientTokens.text)),
          const SizedBox(width: 2),
          Expanded(
              child: Text(title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: PatientTokens.text))),
          ...actions,
        ]),
      );
}

/// A short label for a fixed-width tile. With large system text or long
/// Swahili words it shrinks just enough that no word is split across lines
/// and nothing is cut off, down to [minScale] of its size; past that it
/// ellipsizes.
class AfyaFitText extends StatelessWidget {
  const AfyaFitText(this.text,
      {super.key,
      required this.style,
      this.maxLines = 2,
      this.textAlign = TextAlign.center,
      this.minScale = 0.7,
      this.maxWidth});
  final String text;

  /// The width the label gets. Pass it where a parent measures intrinsic
  /// sizes (e.g. IntrinsicHeight), which cannot host a LayoutBuilder.
  final double? maxWidth;
  final TextStyle style;
  final int maxLines;
  final TextAlign textAlign;
  final double minScale;

  @override
  Widget build(BuildContext context) => maxWidth != null
      ? _fit(context, maxWidth!)
      : LayoutBuilder(builder: (context, c) => _fit(context, c.maxWidth));

  Widget _fit(BuildContext context, double available) {
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final base = DefaultTextStyle.of(context).style.merge(style);
    final size = base.fontSize ?? 14;
    final width = available - 0.5;
    TextPainter paint(String t, double f, {int? lines}) => TextPainter(
        text: TextSpan(text: t, style: base.copyWith(fontSize: size * f)),
        textDirection: direction,
        textScaler: scaler,
        maxLines: lines)
      ..layout(maxWidth: lines == null ? double.infinity : width);
    var factor = 1.0;
    if (width.isFinite && width > 0) {
      for (final word in text.split(RegExp(r'\s+'))) {
        if (word.isEmpty) continue;
        final w = paint(word, 1).width;
        if (w > width) factor = math.min(factor, width / w);
      }
      while (factor > minScale &&
          paint(text, factor, lines: maxLines).didExceedMaxLines) {
        factor -= 0.04;
      }
      factor = math.max(factor, minScale);
    }
    return Text(text,
        textAlign: textAlign,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(fontSize: size * factor));
  }
}
