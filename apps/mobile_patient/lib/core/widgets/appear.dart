// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import 'entrances.dart';

/// Glides its child up into place (product owner, 2026-12-24), the same motion
/// as the Care app, the first time its screen is opened since the app started;
/// later it is simply there (see [Entrances]). It is on screen from the
/// first frame and never fades: a fade showed a blank page first, then cards
/// popping in one by one ("opening every section provides a short glitch").
/// [index] settles the items of a list or grid one after another. Items a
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
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final scrolling =
        Scrollable.maybeOf(context)?.position.isScrollingNotifier.value ??
            false;
    if (still) {
      _c.value = 1;
    } else if (_c.isDismissed) {
      !scrolling && _unseen() ? _c.forward() : _c.value = 1;
    }
  }

  bool _unseen() => Entrances.take(context, (
        widget.key,
        widget.index,
        widget.child.runtimeType,
        widget.child.key,
      ));

  @override
  void didUpdateWidget(Appear old) {
    super.didUpdateWidget(old);
    // Something else in the same place (a list where a spinner was) arrives
    // too; the same content with new data stays put.
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!still && !Widget.canUpdate(old.child, widget.child) && _unseen()) {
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
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: _t,
      // Drawn once; only its place changes from frame to frame.
      child: RepaintBoundary(child: widget.child),
      builder: (_, child) => Transform.translate(
          offset: Offset(0, 16 * (1 - _t.value)), child: child));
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
