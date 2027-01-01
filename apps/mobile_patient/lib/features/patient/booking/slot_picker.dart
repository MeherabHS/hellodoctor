// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/tokens.dart';
import '../../../l10n/app_localizations.dart';

/// One bookable time; [start] is already in Kenya time.
typedef SlotChoice = ({String id, DateTime start});

/// The calendar day of [start].
DateTime slotDay(DateTime start) =>
    DateTime(start.year, start.month, start.day);

/// The days that have a time in [slots], earliest first.
List<DateTime> slotDays(Iterable<SlotChoice> slots) =>
    {for (final s in slots) slotDay(s.start)}.toList()..sort();

/// Choosing a day, then a time on that day. Booking a doctor and booking a
/// Peer Navigator both use it, so the two always look and work the same
/// (product owner, 2026-12-24).
class SlotPicker extends StatelessWidget {
  const SlotPicker(
      {super.key,
      required this.slots,
      required this.selectedDay,
      required this.selectedSlotId,
      required this.onDay,
      required this.onSlot});
  final List<SlotChoice> slots;
  final DateTime? selectedDay;
  final String? selectedSlotId;
  final ValueChanged<DateTime> onDay;
  final ValueChanged<String> onSlot;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).toString();
    final times = [
      for (final s in slots)
        if (slotDay(s.start) == selectedDay) s
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final day in slotDays(slots))
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _DateCard(
                key: ValueKey(
                    'slot-day-${DateFormat('yyyy-MM-dd', 'en').format(day)}'),
                day: day,
                locale: locale,
                selected: selectedDay == day,
                onTap: () => onDay(day),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 14),
      Text(l10n.bookingAvailableSlots,
          style: const TextStyle(
              fontWeight: FontWeight.w800, color: PatientTokens.text)),
      const SizedBox(height: 2),
      Text(l10n.bookingTimesEat,
          style: const TextStyle(fontSize: 11, color: PatientTokens.textSub)),
      const SizedBox(height: 8),
      if (times.isEmpty)
        Text(l10n.bookingNoSlotsOnDate,
            style: const TextStyle(color: PatientTokens.textSub))
      else
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in times)
            _TimeChip(
              key: ValueKey('slot-${s.id}'),
              text: DateFormat('hh:mm a', 'en').format(s.start),
              selected: selectedSlotId == s.id,
              onTap: () => onSlot(s.id),
            ),
        ]),
    ]);
  }
}

/// Weekday, day and month: without the month, Monday 1 February and Monday
/// 1 March looked the same (edge cases 2027-01-01, EC-18).
class _DateCard extends StatelessWidget {
  const _DateCard(
      {super.key,
      required this.day,
      required this.locale,
      required this.selected,
      required this.onTap});
  final DateTime day;
  final String locale;
  final bool selected;
  final VoidCallback onTap;

  Widget _small(String text) => Text(text,
      style: TextStyle(
          fontSize: 10,
          color: selected ? const Color(0xE6FFFFFF) : PatientTokens.textSub));

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        label: DateFormat('EEEE d MMMM', locale).format(day),
        excludeSemantics: true,
        onTap: onTap,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            // Grows with very large text.
            constraints: const BoxConstraints(minWidth: 52, minHeight: 62),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            decoration: BoxDecoration(
              color: selected ? PatientTokens.primary : PatientTokens.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color:
                      selected ? PatientTokens.primary : PatientTokens.border),
            ),
            child:
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              _small(DateFormat.E(locale).format(day)),
              Text('${day.day}',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      color: selected ? Colors.white : PatientTokens.text)),
              _small(DateFormat.MMM(locale).format(day)),
            ]),
          ),
        ),
      );
}

class _TimeChip extends StatelessWidget {
  const _TimeChip(
      {super.key,
      required this.text,
      required this.selected,
      required this.onTap});
  final String text;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: selected ? PatientTokens.primary : PatientTokens.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color:
                      selected ? PatientTokens.primary : PatientTokens.border),
            ),
            child: Text(text,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : PatientTokens.text)),
          ),
        ),
      );
}
