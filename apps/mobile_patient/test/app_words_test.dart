import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/app_words.dart';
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
}
