// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Light mode for weak phones (product owner, 2026-12-24): when Android marks
/// the phone as low-memory, or it has less than 3 GB, decorative motion and
/// live blur are off. Colours, cards and layout stay the same, and there is
/// nothing to set.
abstract final class LightMode {
  static const channel = MethodChannel('hellodoctor/device_class');

  /// Off until [detect] says otherwise, so the first frame never waits.
  static bool on = false;

  /// Asks once, at start-up. Any failure leaves the full look.
  static Future<void> detect() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      on = await channel.invokeMethod<bool>('lowMemory') ?? false;
    } catch (_) {
      on = false;
    }
  }
}
