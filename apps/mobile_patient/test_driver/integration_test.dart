// Host side of `flutter drive` for integration_test/: saves the screenshots
// the on-device tests take into E2E_SHOTS (default build/e2e_shots).
import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() => integrationDriver(
      onScreenshot: (name, bytes, [args]) async {
        final dir = Platform.environment['E2E_SHOTS'] ?? 'build/e2e_shots';
        final file = File('$dir/$name.png');
        await file.create(recursive: true);
        await file.writeAsBytes(bytes);
        return true;
      },
    );
