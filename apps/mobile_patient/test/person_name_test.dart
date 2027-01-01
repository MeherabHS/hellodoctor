// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/validation/person_name.dart';

void main() {
  // The same lists as in the server's person_name_tests.
  test('a name has letters and no digits', () {
    for (final name in [
      'Amina Wanjiru',
      " Ng'ang'a ",
      'Ng’ang’a',
      'Anne-Marie',
      'José Óscar',
      'Dr. Otieno, M. (Jr)',
      'محمد',
    ]) {
      expect(isPersonName(name), isTrue, reason: name);
    }
    for (final other in [
      'coolboy76',
      '76coolboy',
      'Cool 7 Boy',
      'Amina ٣',
      'Amina²',
      'cool_boy',
      '@amina',
      'amina@example.test',
      '<b>Amina</b>',
      '-Amina',
      '...',
      '',
    ]) {
      expect(isPersonName(other), isFalse, reason: other);
    }
    for (final sign in r'!"#$%&*+/:;<=>?@[\]^_{|}~'.split('')) {
      expect(isPersonName('Amina$sign'), isFalse, reason: sign);
    }
    for (final sign in "'(),-.`".split('')) {
      expect(isPersonName('Amina$sign'), isTrue, reason: sign);
    }
  });
}
