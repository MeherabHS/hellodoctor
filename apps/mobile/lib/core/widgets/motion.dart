// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../device/light_mode.dart';
import '../theme/care_glass.dart';

/// Motion for the Care app, Doctor and Peer Navigator (product owner,
/// 2026-12-24). Short, played once and only ever decorative: content is there
/// from the first frame, nothing waits for an animation, and everything holds
/// still when the phone's "remove animations" setting is on or the phone is
/// weak (see [LightMode]). Every effect
/// ends by itself (no timers, no endless loops except [Skeleton], which only
/// shows while loading).
bool motionOff(BuildContext context) =>
    LightMode.on || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);

/// Fades its child in with a small rise when it first appears. [index]
/// staggers the items of a list; items past the first screenful do not wait.
/// Give it a new key (such as the selected tab) to play again. Items a list
/// builds while it is being scrolled are simply there, so scrolling back up
/// never replays them.
class Appear extends StatefulWidget {
  const Appear({super.key, this.index = 0, required this.child});
  final int index;
  final Widget child;

  @override
  State<Appear> createState() => _AppearState();
}

class _AppearState extends State<Appear> with SingleTickerProviderStateMixin {
  static const _step = 45, _play = 280, _staggered = 8;
  late final int _wait =
      widget.index < _staggered ? math.max(0, widget.index) * _step : 0;
  late final _c = AnimationController(
      vsync: this, duration: Duration(milliseconds: _wait + _play));
  late final _t = CurvedAnimation(
      parent: _c,
      curve: Interval(_wait / (_wait + _play), 1, curve: Curves.easeOutCubic));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scrolling =
        Scrollable.maybeOf(context)?.position.isScrollingNotifier.value ??
            false;
    if (motionOff(context) || (_c.isDismissed && scrolling)) {
      _c.value = 1;
    } else if (_c.isDismissed) {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _t.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
      opacity: _t,
      child: AnimatedBuilder(
          animation: _t,
          child: widget.child,
          builder: (_, child) => Transform.translate(
              offset: Offset(0, 14 * (1 - _t.value)), child: child)));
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
          child: widget.child));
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
/// appears, then rests.
class PulseDot extends StatefulWidget {
  const PulseDot({super.key, required this.color, this.size = 10});
  final Color color;
  final double size;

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
      _c.forward();
    }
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
  Widget build(BuildContext context) {
    final g = context.glass;
    return Semantics(
        label: 'Loading',
        child: IgnorePointer(
            child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                padding: widget.padding,
                child: AnimatedBuilder(
                    animation: _c,
                    builder: (_, __) => Column(children: [
                          for (var i = 0; i < widget.count; i++)
                            Container(
                                height: widget.height,
                                margin: EdgeInsets.only(bottom: widget.gap),
                                decoration: BoxDecoration(
                                    borderRadius:
                                        BorderRadius.circular(widget.radius),
                                    border: Border.all(color: g.cardLine),
                                    gradient: LinearGradient(
                                        begin: Alignment(-3 + 4 * _c.value, 0),
                                        end: Alignment(-1 + 4 * _c.value, 0),
                                        colors: [
                                          g.selected,
                                          g.card,
                                          g.selected
                                        ])))
                        ])))));
  }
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
