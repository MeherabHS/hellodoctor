// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';

/// Asks for a date of birth: the one [chosen] before, or else today (product
/// owner, 2026-12-26). It used to open 30, 25 or 10 years back, which looked
/// like a date somebody had filled in. From today it is a long way back, so
/// the list of years comes first.
Future<DateTime?> pickBirthDate(BuildContext context,
    {String chosen = ''}) async {
  final today = DateUtils.dateOnly(DateTime.now()), first = DateTime(1900);
  final before = DateTime.tryParse(chosen.trim());
  final known =
      before != null && !before.isBefore(first) && !before.isAfter(today);
  var start = known ? before : today;
  var list = known ? DatePickerMode.day : DatePickerMode.year;
  while (true) {
    final picked = await showDatePicker(
        context: context,
        firstDate: first,
        lastDate: today,
        initialDate: start,
        initialDatePickerMode: list);
    if (picked == null || !context.mounted) return null;
    if (picked == before || !_onlyYearChosen(picked, today)) return picked;
    if (await _isRight(context, picked)) return picked;
    if (!context.mounted) return null;
    start = picked;
    list = DatePickerMode.day;
  }
}

/// Choosing a year keeps today's day and month, so whoever then presses OK
/// was "born" on today's date, and was wished a happy birthday at once
/// (product owner, 2026-12-27).
bool _onlyYearChosen(DateTime picked, DateTime today) =>
    picked.year != today.year &&
    picked.month == today.month &&
    picked.day ==
        math.min(
            today.day, DateUtils.getDaysInMonth(picked.year, picked.month));

/// Some people are born on this day, so it is asked, not refused.
Future<bool> _isRight(BuildContext context, DateTime picked) async =>
    await showDialog<bool>(
        context: context,
        builder: (dialog) {
          final l10n = AppLocalizations.of(dialog);
          return AlertDialog(
              title: Text(l10n.birthDateCheck(
                  DateFormat('d MMMM yyyy', l10n.localeName).format(picked))),
              content: Text(l10n.birthDateCheckBody),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(l10n.birthDateChooseAgain)),
                TextButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(l10n.birthDateIsRight)),
              ]);
        }) ??
    false;

/// True for the date the calendar opens on: whoever signs up was not born
/// today, so OK was pressed without choosing.
bool birthDateNotChosen(DateTime picked) =>
    DateUtils.isSameDay(picked, DateTime.now());

/// As the server wants it: 2001-04-23.
String birthDateText(DateTime date) => date.toIso8601String().substring(0, 10);
