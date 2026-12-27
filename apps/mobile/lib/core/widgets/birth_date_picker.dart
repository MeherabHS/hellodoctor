// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Asks for a date of birth: the one [chosen] before, or else today (product
/// owner, 2026-12-26; the same as in the Patient app). From today it is a long
/// way back, so the list of years comes first.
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
          return AlertDialog(
              title: Text('Born on ${birthDateWords(picked)}?'),
              content: const Text("That is today's day and month. If you "
                  'chose only the year, choose the month and day too.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: const Text('Choose again')),
                TextButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: const Text('Yes, that is right')),
              ]);
        }) ??
    false;

/// True for the date the calendar opens on: whoever signs up was not born
/// today, so OK was pressed without choosing.
bool birthDateNotChosen(DateTime picked) =>
    DateUtils.isSameDay(picked, DateTime.now());

/// As the server wants it: 2001-04-23.
String birthDateText(DateTime date) => date.toIso8601String().substring(0, 10);

/// As people read it: 23 April 2001. The sign-up forms are in English only.
String birthDateWords(DateTime date) =>
    DateFormat('d MMMM yyyy', 'en_US').format(date);

const birthDateMissing = 'Select your date of birth.';

/// What is wrong with the date of birth [chosen] (as [birthDateText]) on a
/// Doctor's or Peer Navigator's sign-up form, or null. Counts like the
/// server's `age_on`: by month and day, so whoever was born on 29 February
/// turns 18 on 1 March.
String? birthDateProblem(String chosen, {DateTime? now}) {
  final born = DateTime.tryParse(chosen);
  if (born == null) return birthDateMissing;
  final today = now ?? DateTime.now();
  final hadBirthday = today.month > born.month ||
      (today.month == born.month && today.day >= born.day);
  final age = today.year - born.year - (hadBirthday ? 0 : 1);
  return age < 18 ? 'You must be at least 18 years old to register.' : null;
}
