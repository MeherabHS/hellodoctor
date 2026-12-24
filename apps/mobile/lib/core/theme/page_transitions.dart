// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../widgets/kenyan_ring.dart';

/// Screen changes: a short fade with a slight rise, about 0.2 s.
///
/// Flutter's default Android transition (fade-forwards) takes 800 ms, which
/// made every screen change feel slow. Android only (widget tests run as
/// Android too); iOS keeps its default transition and swipe-back gesture.
class FastPageTransitionsBuilder extends PageTransitionsBuilder {
  const FastPageTransitionsBuilder({this.frosted = false});

  /// Each screen carries the frosted page and the Kenyan ring behind it, so
  /// it stays solid while it fades in over the one before.
  final bool frosted;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 180);

  static final _fade = CurveTween(curve: Curves.easeOut);
  static final _ease = CurveTween(curve: Curves.easeOutCubic);
  static final _rise = Tween<Offset>(begin: _start, end: Offset.zero);
  static const _start = Offset(0, 0.03);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return FadeTransition(
      opacity: animation.drive(_fade),
      child: SlideTransition(
        position: animation.drive(_ease).drive(_rise),
        child: frosted ? KenyanRingBackdrop(child: child) : child,
      ),
    );
  }
}

/// iOS keeps its own slide and swipe-back, on the frosted page.
class FrostedCupertinoPageTransitionsBuilder extends PageTransitionsBuilder {
  const FrostedCupertinoPageTransitionsBuilder();

  static const _cupertino = CupertinoPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      _cupertino.buildTransitions(route, context, animation, secondaryAnimation,
          KenyanRingBackdrop(child: child));
}

const fastPageTransitions = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: FastPageTransitionsBuilder(),
    TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
  },
);

/// The signed-in Doctor app: the same screen changes on the frosted page.
const frostedPageTransitions = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: FastPageTransitionsBuilder(frosted: true),
    TargetPlatform.iOS: FrostedCupertinoPageTransitionsBuilder(),
  },
);
