import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/app_words.dart';
import 'package:hellodoctor_mobile_patient/core/utils/time_format.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

// B10 (bug audit 2026-12-22): cubit fallback errors (profile save and
// others) were English in Kiswahili mode.
void main() {
  tearDown(() => currentWords = null);
  test('words outside widgets follow the language, English without it', () {
    expect(
        say((t) => t.authUnableToSaveProfile, 'Unable to save your profile.'),
        'Unable to save your profile.');
    currentWords = () => lookupAppLocalizations(const Locale('sw'));
    expect(
        say((t) => t.authUnableToSaveProfile, 'Unable to save your profile.'),
        'Imeshindikana kuhifadhi wasifu wako.');
  });

  // B15 (bug audit 2026-12-22): month names were English in Kiswahili mode.
  test("another day's date uses the language's month name", () {
    final instant = DateTime.utc(2026, 12, 20, 7, 30);
    final now = DateTime.utc(2026, 12, 23, 7, 30);
    expect(formatEatDateTime(instant, now: now), startsWith('20 Dec, '));
    currentWords = () => lookupAppLocalizations(const Locale('sw'));
    expect(formatEatDateTime(instant, now: now), startsWith('20 Des, '));
  });
}
