// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../widgets/kenyan_ring.dart';

/// Screen changes: the new screen replaces the old one in a single frame, and
/// its cards glide into place (see `Appear`).
///
/// There is no fade on purpose. Every screen shares the same page, ring and
/// bottom bar, so fading one over the other showed both for 0.2 s: doubled
/// text, two bars and two rings (product owner, 2026-12-24: "opening every
/// section provides a short glitch"). It also made the phone draw two whole
/// screens for every frame. Android only (widget tests run as Android too);
/// iOS keeps its default transition and swipe-back gesture.
class FastPageTransitionsBuilder extends PageTransitionsBuilder {
  const FastPageTransitionsBuilder({this.frosted = false});

  /// Each screen carries the frosted page and the Kenyan ring behind it.
  final bool frosted;

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      frosted ? KenyanRingBackdrop(child: child) : child;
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
