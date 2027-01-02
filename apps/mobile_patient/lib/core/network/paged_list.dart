// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/widgets.dart';

/// A list the server sends in parts: the first part when the page opens, the
/// next one when the reader gets near the end. The phone asks for nothing it
/// does not show, and an answer to an older search is dropped.
class PagedList<T> extends ChangeNotifier {
  PagedList(this._ask, {required this.idOf, this.size = 25, List<T>? saved})
      : items = saved;

  final Future<(List<T>, int)> Function(int limit, int offset) _ask;
  final Object Function(T) idOf;
  final int size;

  /// What is on the screen; null before the first answer.
  List<T>? items;
  int total = 0;
  Object? error;
  bool loading = false;
  bool _closed = false;
  int _round = 0;
  Timer? _typing;

  bool get hasMore => items != null && items!.length < total;

  /// The first part, for a new search or filter too.
  Future<void> first() => _load(size, 0);

  /// What is on the screen once more, in one request: the first hundred are
  /// read again, and whoever was loaded below them stays.
  Future<void> again() =>
      _load((items?.length ?? 0).clamp(size, 100), 0, keepRest: true);

  Future<void> more() async {
    if (!loading && hasMore) await _load(size, items!.length);
  }

  /// A search is sent when no letter was typed for a moment.
  void typed() {
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 350), first);
  }

  Future<void> _load(int limit, int offset, {bool keepRest = false}) async {
    final round = ++_round;
    loading = true;
    error = null;
    if (offset > 0) notifyListeners();
    try {
      final (part, all) = await _ask(limit, offset);
      if (_closed || round != _round) return;
      // Somebody new may have moved a person into the next part.
      final seen = {if (offset > 0) ...items!.map(idOf)};
      final rest = keepRest && part.isNotEmpty ? items?.skip(limit) : null;
      items = [
        if (offset > 0) ...items!,
        ...part.where((x) => seen.add(idOf(x))),
        ...?rest?.where((x) => seen.add(idOf(x))),
      ];
      // An empty part is the end, whatever the count said.
      total = part.isEmpty ? items!.length : all;
    } catch (e) {
      if (_closed || round != _round) return;
      error = e;
    }
    loading = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    _typing?.cancel();
    super.dispose();
  }
}

/// Asks for the next part shortly before the end of the list is reached.
class LoadNearEnd extends StatelessWidget {
  const LoadNearEnd({super.key, required this.list, required this.child});
  final PagedList<Object?> list;
  final Widget child;
  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) {
          if (n.metrics.axis == Axis.vertical &&
              n.metrics.extentAfter < 600 &&
              list.error == null) {
            unawaited(list.more());
          }
          return false;
        },
        child: child,
      );
}
