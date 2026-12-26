// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

/// Which entrances have been played since the app started. The contents of a
/// screen glide in the first time it is opened; every later time they are
/// simply there (product owner, 2026-12-26).
abstract final class Entrances {
  static final _first = <int, _FirstVisit>{};

  /// Whether the entrance at [context] still has to be played, which counts
  /// as played from now on. [what] tells apart two that share a place, such
  /// as the lists of two tabs.
  static bool take(BuildContext context, Object what) {
    // A screen is told by the widgets around the entrance, and one entrance
    // on it from another by its place on the screen.
    var screen = 0, place = 0;
    Element? page, outermost;
    void read(Element e) {
      final slot = e.slot;
      place = Object.hash(
          place, slot is IndexedSlot ? slot.index : (slot is int ? slot : 0));
    }

    read(context as Element);
    context.visitAncestorElements((e) {
      if (e.widget is Navigator) return false;
      screen = Object.hash(screen, e.widget.runtimeType);
      outermost = e;
      if (page != null) return true;
      final widget = e.widget;
      if (widget is Scaffold || widget is BottomSheet || widget is Dialog) {
        page = e;
      } else {
        read(e);
      }
      return true;
    });
    final here = page ?? outermost ?? context;
    final entrance = Object.hash(place, what);
    final visit = _first[screen];
    if (visit == null) {
      _first[screen] = _FirstVisit(here, entrance);
      return true;
    }
    return identical(visit.page.target, here) && visit.played.add(entrance);
  }

  /// As after a restart of the app.
  @visibleForTesting
  static void forget() => _first.clear();
}

class _FirstVisit {
  _FirstVisit(Element page, int entrance)
      : page = WeakReference(page),
        played = {entrance};

  /// The screen as it was opened then; opened again it is another one.
  final WeakReference<Element> page;
  final Set<int> played;
}
