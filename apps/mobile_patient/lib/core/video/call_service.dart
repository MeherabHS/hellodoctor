// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/services.dart';

/// "Call in progress" while a call runs (product owner, 2026-12-28): keeps the
/// voice going when the person looks at another app, and leads back to the
/// call in one tap. Android only (CallService.java); a phone that refuses it
/// keeps the call as it was before.
abstract final class CallService {
  static const channel = MethodChannel('hellodoctor/call_service');

  /// Only counts while the app is on screen, so it is asked again on return.
  static Future<void> start({required String title, required String text}) =>
      _ask('start', {'title': title, 'text': text});

  static Future<void> stop() => _ask('stop');

  static Future<void> _ask(String method, [Object? details]) async {
    try {
      await channel.invokeMethod<void>(method, details);
    } catch (_) {}
  }
}
