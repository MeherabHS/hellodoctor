// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

/// Fades its child in with a small rise when it first appears (product owner,
/// 2026-12-24), the same motion as the Care app. [index] staggers the items
/// of a list or grid; items past the first screenful do not wait. Items a
/// list builds while it is being scrolled are simply there. Still when
/// Android's "remove animations" is on, and on weak phones.
class Appear extends StatefulWidget {
  const Appear({super.key, this.index = 0, required this.child});
  final int index;
  final Widget child;

  @override
  State<Appear> createState() => _AppearState();
}

class _AppearState extends State<Appear> with SingleTickerProviderStateMixin {
  static const _step = 45, _play = 280, _staggered = 9;
  late final int _wait = widget.index < _staggered ? widget.index * _step : 0;
  late final _c = AnimationController(
      vsync: this, duration: Duration(milliseconds: _wait + _play));
  late final _t = CurvedAnimation(
      parent: _c,
      curve: Interval(_wait / (_wait + _play), 1, curve: Curves.easeOutCubic));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final scrolling =
        Scrollable.maybeOf(context)?.position.isScrollingNotifier.value ??
            false;
    if (still || (_c.isDismissed && scrolling)) {
      _c.value = 1;
    } else if (_c.isDismissed) {
      _c.forward();
    }
  }

  @override
  void didUpdateWidget(Appear old) {
    super.didUpdateWidget(old);
    // Something else in the same place (a list where a spinner was) arrives
    // too; the same content with new data stays put.
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!still && !Widget.canUpdate(old.child, widget.child)) {
      _c.forward(from: 0);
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

/// The items of a page's list, arriving one after another. Gaps between them
/// take no turn, and a keyed item keeps its key's identity.
List<Widget> appearAll(List<Widget> children) {
  var index = 0;
  return [
    for (final child in children)
      if (child is SizedBox && child.child == null)
        child
      else
        Appear(
            key: child.key == null ? null : ValueKey(('appear', child.key)),
            index: index++,
            child: child),
  ];
}
