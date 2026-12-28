// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/foundation.dart';

import '../network/api_client.dart';

/// The consultation call this phone is in, remembered until the person leaves
/// it. When Android closes the app meanwhile, the next opening offers the way
/// back (product owner, 2026-12-28). Holds the appointment's id and a time,
/// nothing about the person.
abstract final class CallInProgress {
  static const _key = 'call_in_progress';
  static const _forgetAfter = Duration(hours: 2);

  static TokenStore _store = SecureTokenStore();

  @visibleForTesting
  static set store(TokenStore value) {
    _store = value;
    _last = null;
  }

  /// One after the other: a call that ends at once must not be remembered.
  static Future<void>? _last;
  static Future<void> _then(Future<void> Function() job) =>
      _last = (_last?.then((_) => job()) ?? job()).catchError((_) {});

  static Future<void> began(String appointmentId) => _then(() => _store.write(
      _key, '${DateTime.now().millisecondsSinceEpoch} $appointmentId'));

  static Future<void> ended() => _then(() => _store.delete(_key));

  /// The call the app was closed in, if that was not long ago.
  static Future<String?> interrupted() async {
    String? found;
    await _then(() async {
      final parts = (await _store.read(_key))?.split(' ');
      if (parts == null) return;
      final at = int.tryParse(parts.first);
      if (at == null || parts.length != 2) return;
      final age =
          DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at));
      if (!age.isNegative && age < _forgetAfter) {
        found = parts[1];
      } else {
        await _store.delete(_key);
      }
    });
    return found;
  }
}
