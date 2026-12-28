// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/theme/tokens.dart';
import '../../../l10n/app_localizations.dart';
import '../modules/afya_module_widgets.dart';
import 'booking_cubit.dart';

/// Says that the chosen time is kept, counting down, or why it no longer is.
/// Nothing while there is nothing to say.
class SlotHoldNotice extends StatefulWidget {
  const SlotHoldNotice(
      {super.key, required this.holdUntil, required this.note});
  final DateTime? holdUntil;
  final SlotNote? note;

  @override
  State<SlotHoldNotice> createState() => _SlotHoldNoticeState();
}

class _SlotHoldNoticeState extends State<SlotHoldNotice> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _count();
  }

  @override
  void didUpdateWidget(covariant SlotHoldNotice old) {
    super.didUpdateWidget(old);
    if (old.holdUntil != widget.holdUntil) _count();
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _count() {
    _tick?.cancel();
    _tick = widget.holdUntil == null
        ? null
        : Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final left = widget.holdUntil?.difference(DateTime.now());
    if (left != null && left > Duration.zero) {
      final seconds = (left.inMilliseconds / 1000).ceil();
      final clock =
          '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
      final soon = seconds <= 30;
      return _card(
          icon: Icons.timer_outlined,
          color: soon ? PatientTokens.amberCard : PatientTokens.mintCard,
          title: l.slotHoldTitle,
          body: soon ? l.slotHoldSoon(clock) : l.slotHoldBody(clock));
    }
    final words = switch (widget.note) {
      SlotNote.busy => (l.slotBusyTitle, l.slotBusyBody),
      SlotNote.taken => (l.slotTakenTitle, l.slotTakenBody),
      SlotNote.over => (l.slotOverTitle, l.slotOverBody),
      null => null,
    };
    if (words == null) return const SizedBox.shrink();
    // Read out by itself: it comes without the patient doing anything.
    return Semantics(
        liveRegion: true,
        child: _card(
            icon: Icons.info_outline_rounded,
            color: PatientTokens.amberCard,
            title: words.$1,
            body: words.$2));
  }

  Widget _card(
          {required IconData icon,
          required Color color,
          required String title,
          required String body}) =>
      Padding(
        key: const ValueKey('slot-hold-notice'),
        padding: const EdgeInsets.only(bottom: 10),
        child: AfyaCard(
          color: color,
          shadow: false,
          child: Row(children: [
            Icon(icon, size: 24, color: PatientTokens.navy),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: PatientTokens.navy)),
                    const SizedBox(height: 2),
                    Text(body,
                        style: const TextStyle(
                            fontSize: 12.5, color: PatientTokens.ink)),
                  ]),
            ),
          ]),
        ),
      );
}
