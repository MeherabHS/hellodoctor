// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../device/light_mode.dart';
import '../theme/care_glass.dart';
import 'entrances.dart';

/// Motion for the Care app, Doctor and Peer Navigator (product owner,
/// 2026-12-24). Short, played once and only ever decorative: content is there
/// from the first frame, nothing waits for an animation, and everything holds
/// still when the phone's "remove animations" setting is on or the phone is
/// weak (see [LightMode]). Every effect
/// ends by itself (no timers, no endless loops except [Skeleton], which only
/// shows while loading).
bool motionOff(BuildContext context) =>
    LightMode.on || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);

/// Glides its child up into place the first time its screen is opened since the
/// app started; later it is simply there (see [Entrances]). It is on screen from
/// the first frame and never fades: a fade showed a blank page first, then
/// cards popping in one by one (product owner, 2026-12-24: "opening every
/// section provides a short glitch"). [index] settles the items of a list one
/// after another.
/// With a new key (such as the selected tab) it is another one, which plays
/// once too. Items a list
/// builds while it is being scrolled are simply there, so scrolling back up
/// never replays them.
class Appear extends StatefulWidget {
  const Appear(
      {super.key, this.index = 0, this.always = false, required this.child});
  final int index;

  /// Not a screen's entrance but news on it (a message that arrives, a count
  /// that changes): it plays every time.
  final bool always;
  final Widget child;

  @override
  State<Appear> createState() => _AppearState();
}

class _AppearState extends State<Appear> with SingleTickerProviderStateMixin {
  // All start together and each takes a little longer than the one before.
  static const _first = 240, _more = 35, _last = 8;
  late final _c = AnimationController(
      vsync: this,
      duration: Duration(
          milliseconds: _first + _more * widget.index.clamp(0, _last)));
  late final _t = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scrolling =
        Scrollable.maybeOf(context)?.position.isScrollingNotifier.value ??
            false;
    if (motionOff(context)) {
      _c.value = 1;
    } else if (_c.isDismissed) {
      final play = !scrolling &&
          (widget.always ||
              Entrances.take(context, (widget.key, widget.index)));
      play ? _c.forward() : _c.value = 1;
    }
  }

  @override
  void dispose() {
    _t.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: _t,
      // Drawn once; only its place changes from frame to frame.
      child: RepaintBoundary(child: widget.child),
      builder: (_, child) => Transform.translate(
          offset: Offset(0, 16 * (1 - _t.value)), child: child));
}

/// Presses its child in a little while a finger is down and springs back on
/// release or once the finger scrolls. A completed press gives a light haptic
/// tick; a scroll that starts on the child gives none.
class Pressable extends StatefulWidget {
  const Pressable(
      {super.key, required this.child, this.scale = .97, this.enabled = true});
  final Widget child;
  final double scale;

  /// A disabled control neither moves nor ticks.
  final bool enabled;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  Offset _touch = Offset.zero;

  void _set(bool down) {
    if (!widget.enabled) down = false;
    // Moves and releases still arrive after the child has gone.
    if (!mounted || _down == down) return;
    setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) => Listener(
      onPointerDown: (event) {
        _touch = event.position;
        _set(true);
      },
      onPointerMove: (event) {
        if ((event.position - _touch).distance > kTouchSlop) _set(false);
      },
      onPointerUp: (_) {
        if (mounted && _down && !motionOff(context)) {
          HapticFeedback.selectionClick();
        }
        _set(false);
      },
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
          scale: _down && !motionOff(context) ? widget.scale : 1,
          duration: Duration(milliseconds: _down ? 90 : 160),
          curve: Curves.easeOut,
          // No filterQuality: it draws through an extra picture filter, which
          // froze the very first press while the phone prepared it.
          child: RepaintBoundary(child: widget.child)));
}

/// A number that rolls to its new value when it changes. The first value
/// shows at once, so a count is never wrong on screen.
class RollingNumber extends StatelessWidget {
  const RollingNumber(this.value, {super.key, this.style});
  final int value;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
      duration: Duration(milliseconds: motionOff(context) ? 0 : 260),
      switchInCurve: Curves.easeOutCubic,
      transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
              position: Tween(begin: const Offset(0, .35), end: Offset.zero)
                  .animate(animation),
              child: child)),
      child: Text('$value', key: ValueKey(value), style: style));
}

/// A result mark (answer published, prescription sent) that swells into
/// place once.
class SuccessTick extends StatelessWidget {
  const SuccessTick(
      {super.key, required this.color, this.size = 44, this.icon});
  final Color color;
  final double size;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
      tween: Tween(begin: motionOff(context) ? 1 : .4, end: 1),
      duration: Duration(milliseconds: motionOff(context) ? 0 : 420),
      curve: Curves.easeOutBack,
      builder: (_, t, child) => Transform.scale(scale: t, child: child),
      child:
          Icon(icon ?? Icons.check_circle_rounded, size: size, color: color));
}

/// A status dot (online, patient waiting) that pulses three times when it
/// appears, then rests. A pulse paints the whole screen again for three
/// seconds, so a dot on a page that is opened all the time pulses [once].
class PulseDot extends StatefulWidget {
  const PulseDot(
      {super.key, required this.color, this.size = 10, this.once = false});
  final Color color;
  final double size;

  /// Only the first time since the app started; a new colour still pulses.
  final bool once;
  static bool _shown = false;

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot>
    with SingleTickerProviderStateMixin {
  static const _pulses = 3;
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100 * _pulses));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (motionOff(context)) {
      _c.value = 1;
    } else if (_c.isDismissed) {
      widget.once && PulseDot._shown ? _c.value = 1 : _c.forward();
    }
    if (widget.once) PulseDot._shown = true;
  }

  @override
  void didUpdateWidget(PulseDot old) {
    super.didUpdateWidget(old);
    if (old.color != widget.color && !motionOff(context)) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
      dimension: widget.size,
      child: AnimatedBuilder(
          animation: _c,
          builder: (_, __) => CustomPaint(
              painter: _PulsePainter(widget.color,
                  _c.isCompleted ? 0 : (_c.value * _pulses) % 1))));
}

class _PulsePainter extends CustomPainter {
  const _PulsePainter(this.color, this.t);
  final Color color;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero), r = size.shortestSide / 2;
    if (t > 0) {
      canvas.drawCircle(c, r * (1 + 1.3 * t),
          Paint()..color = color.withValues(alpha: .35 * (1 - t)));
    }
    canvas.drawCircle(c, r, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_PulsePainter old) => old.t != t || old.color != color;
}

/// Placeholder cards with a soft light passing over them, shown while a list
/// loads for the first time in place of a spinner.
class Skeleton extends StatefulWidget {
  const Skeleton(
      {super.key,
      this.count = 4,
      this.height = 84,
      this.radius = 16,
      this.gap = 12,
      this.padding = const EdgeInsets.symmetric(horizontal: 18, vertical: 8)});
  final int count;
  final double height, radius, gap;
  final EdgeInsets padding;

  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (motionOff(context)) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
      label: 'Loading',
      child: IgnorePointer(
          child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              padding: widget.padding,
              child: RepaintBoundary(
                  child: CustomPaint(
                      size: Size(double.infinity,
                          widget.count * (widget.height + widget.gap)),
                      painter: _SkeletonPainter(_c, widget, context.glass))))));
}

/// All the placeholders in one drawing. Only the light moves: nothing is
/// built or laid out again from frame to frame.
class _SkeletonPainter extends CustomPainter {
  _SkeletonPainter(this.light, this.cards, this.glass) : super(repaint: light);
  final Animation<double> light;
  final Skeleton cards;
  final CareGlass glass;

  @override
  void paint(Canvas canvas, Size size) {
    final at = 4 * light.value;
    final fill = Paint()
      ..shader = LinearGradient(
              begin: Alignment(-3 + at, 0),
              end: Alignment(-1 + at, 0),
              colors: [glass.selected, glass.card, glass.selected])
          .createShader(Rect.fromLTWH(0, 0, size.width, cards.height));
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..color = glass.cardLine;
    for (var i = 0; i < cards.count; i++) {
      final card = RRect.fromRectAndRadius(
          Rect.fromLTWH(
              0, i * (cards.height + cards.gap), size.width, cards.height),
          Radius.circular(cards.radius));
      canvas
        ..drawRRect(card, fill)
        ..drawRRect(card.deflate(.5), line);
    }
  }

  @override
  bool shouldRepaint(_SkeletonPainter old) =>
      old.cards != cards || old.glass != glass;
}

/// Tabs in one rounded track with a pill that slides to the selected one.
/// Colours come from the caller, so the Doctor and Peer apps keep their own.
class SlidingTabs extends StatelessWidget {
  const SlidingTabs(
      {super.key,
      required this.labels,
      required this.index,
      required this.onChanged,
      required this.track,
      required this.trackLine,
      required this.pill,
      required this.active,
      required this.inactive,
      this.height = 48});
  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;
  final Color track, trackLine, pill, active, inactive;
  final double height;

  @override
  Widget build(BuildContext context) {
    final n = labels.length;
    final time = Duration(milliseconds: motionOff(context) ? 0 : 240);
    return Container(
        height: height,
        decoration: BoxDecoration(
            color: track,
            borderRadius: BorderRadius.circular(height / 2),
            border: Border.all(color: trackLine)),
        child: Stack(children: [
          AnimatedAlign(
              duration: time,
              curve: Curves.easeOutCubic,
              alignment: Alignment(n < 2 ? 0 : -1 + 2 * index / (n - 1), 0),
              child: FractionallySizedBox(
                  widthFactor: 1 / n,
                  heightFactor: 1,
                  child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: DecoratedBox(
                          decoration: BoxDecoration(
                              color: pill,
                              borderRadius:
                                  BorderRadius.circular(height / 2)))))),
          Row(children: [
            for (var i = 0; i < n; i++)
              Expanded(
                  child: Semantics(
                      button: true,
                      selected: i == index,
                      child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                              borderRadius: BorderRadius.circular(height / 2),
                              onTap: () => onChanged(i),
                              child: Center(
                                  child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8),
                                      // Shrinks rather than cutting the word off
                                      // at large text sizes.
                                      child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: AnimatedDefaultTextStyle(
                                              duration: time,
                                              style:
                                                  DefaultTextStyle.of(context)
                                                      .style
                                                      .copyWith(
                                                          fontSize: 13.5,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          color: i == index
                                                              ? active
                                                              : inactive),
                                              child: Text(labels[i],
                                                  maxLines: 1)))))))))
          ])
        ]));
  }
}
