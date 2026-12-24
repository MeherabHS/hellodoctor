// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What the app asks Android itself (DeviceSettings.kt): is this a weak
/// phone, and open Android's own accessibility settings. Reading aloud,
/// colour correction and "remove animations" are Android's; the app follows
/// them and builds none of its own (product owner, 2026-12-24).
abstract final class DeviceSettings {
  static const channel = MethodChannel('hellodoctor/device_settings');

  /// Weak phones (marked low-memory by Android, or under 3 GB) get no
  /// decorative motion and no live blur, the same as the Care app. False
  /// until [detect] says otherwise, so the first frame never waits.
  static final weakPhone = ValueNotifier<bool>(false);

  static Future<void> detect() async =>
      weakPhone.value = await _ask('lowMemory');

  /// Opens Android's accessibility settings, or its colour correction page
  /// where the phone has one. False when the phone would not open them.
  static Future<bool> openAccessibility({bool colours = false}) =>
      _ask('openAccessibility', {'colours': colours});

  static Future<bool> _ask(String method, [Object? arguments]) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await channel.invokeMethod<bool>(method, arguments) ?? false;
    } catch (_) {
      return false;
    }
  }
}
