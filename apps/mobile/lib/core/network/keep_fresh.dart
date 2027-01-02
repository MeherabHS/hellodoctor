// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'connectivity_service.dart';
import 'screen_refresh.dart';

/// Keeps an open page up to date without the user doing anything (product
/// owner, 2026-12-24: a changed slot, article, facility or chat "appears
/// immediately").
///
/// A page opens with the copy saved on the phone and asks the server at the
/// same time; this asks again while the page stays open, and at once when the
/// user comes back to it, to its tab or to the app, or the connection returns.
/// [refresh] must be quiet: it replaces what changed and shows no loading
/// sign, and a failure leaves the page as it is.
///
/// Once a minute is enough for lists: the server counts requests per internet
/// address, and many phones on a mobile network share one. Pages somebody is
/// waiting on ask more often.
class KeepFresh extends StatefulWidget {
  const KeepFresh(
      {super.key,
      required this.refresh,
      required this.child,
      this.every = const Duration(minutes: 1),
      this.connectivity});
  final Future<void> Function() refresh;
  final Duration every;

  /// Nothing is asked while the phone is offline, and at once when the
  /// connection returns. Otherwise the app's own ([ConnectivityService.current]).
  final ConnectivityService? connectivity;
  final Widget child;
  @override
  State<KeepFresh> createState() => _KeepFreshState();
}

class _KeepFreshState extends State<KeepFresh> {
  /// A tab that is not in front does no work.
  bool _shown = true;

  ConnectivityService? get _connectivity =>
      widget.connectivity ?? ConnectivityService.current;

  late final _refresh = ScreenRefresh(() => widget.refresh(),
      interval: widget.every,
      enabled: () => _shown && _connectivity?.isOffline != true,
      networkChanges: _connectivity?.changes);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refresh.attach(context);
    final shown = TickerMode.valuesOf(context).enabled;
    final back = shown && !_shown;
    _shown = shown;
    if (back) {
      unawaited(_refresh
          .run()
          .catchError((Object _) {})
          .whenComplete(_refresh.reschedule));
    }
  }

  @override
  void dispose() {
    _refresh.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
