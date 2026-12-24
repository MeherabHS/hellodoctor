// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';

/// The thin moving line over a page that is being refreshed.
///
/// Its place is always there, so the page does not move when it comes and
/// goes, and it shows only when the refresh takes longer than a second: a page
/// that opens with its last content should not look busy (product owner,
/// 2026-12-24).
class RefreshLine extends StatefulWidget {
  const RefreshLine({super.key, required this.refreshing});
  final bool refreshing;

  static const _patience = Duration(seconds: 1);

  @override
  State<RefreshLine> createState() => _RefreshLineState();
}

class _RefreshLineState extends State<RefreshLine> {
  Timer? _wait;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(covariant RefreshLine old) {
    super.didUpdateWidget(old);
    if (old.refreshing != widget.refreshing) _follow();
  }

  void _follow() {
    _wait?.cancel();
    _slow = false;
    if (!widget.refreshing) return;
    _wait = Timer(RefreshLine._patience, () => setState(() => _slow = true));
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
      height: 2,
      child: _slow ? const LinearProgressIndicator(minHeight: 2) : null);
}
