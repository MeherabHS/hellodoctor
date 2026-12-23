import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/theme/care_colors.dart';

/// Screens that stay light by design (sign-in, registration, onboarding) and
/// may keep reading the const tokens.
const _lightOnly = [
  'lib/features/auth/welcome_pages.dart',
  'lib/features/auth/doctor_registration_page.dart',
  // The step header used only by the two light-only sign-up pages above.
  'lib/features/auth/sign_up_steps.dart',
  'lib/features/auth/forgot_password_page.dart',
  'lib/features/auth/create_new_password_page.dart',
  'lib/features/auth/reset_otp_verify_page.dart',
  'lib/features/auth/password_reset_success_page.dart',
  'lib/features/onboarding/doctor_onboarding_page.dart',
  'lib/features/onboarding/peer_onboarding_page.dart',
  'lib/core/widgets/onboarding_language_switch.dart',
  'lib/core/widgets/startup_error_page.dart',
];

final _constColour =
    RegExp(r'\b(DoctorTokens|PeerTokens)\.(?!(radius|cardRadius|'
        r'chipRadius|navHeight|inputHeight|pad|theme|darkTheme|doctorTheme|'
        r'doctorDarkTheme)\b)[a-z]\w*');

void main() {
  test('dark-mode screens read colours from the theme, not const tokens', () {
    final offenders = <String>[];
    for (final file in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      final path = file.path.replaceAll('\\', '/');
      if (_lightOnly.contains(path) ||
          path.startsWith('lib/core/theme/') ||
          path.startsWith('lib/dev/') ||
          path.startsWith('lib/l10n/')) {
        continue;
      }
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        if (_constColour.hasMatch(line)) offenders.add('$path:${i + 1}');
      }
    }
    expect(offenders, isEmpty,
        reason: 'Use context.care.<colour> so the screen follows dark mode.');
  });

  test('every listed illustration has its dark version', () {
    for (final path in CareColors.darkIllustrations) {
      expect(File(path).existsSync(), isTrue, reason: path);
      final dark = CareColors.dark.illustration(path);
      expect(dark, endsWith('_dark.webp'));
      expect(File(dark).existsSync(), isTrue, reason: dark);
      expect(CareColors.light.illustration(path), path);
    }
    // Art without a dark version is returned unchanged in dark mode.
    expect(CareColors.dark.illustration('assets/auth/welcome_scene.webp'),
        'assets/auth/welcome_scene.webp');
  });
}
