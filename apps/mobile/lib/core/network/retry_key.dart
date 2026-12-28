// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math';

/// The `Idempotency-Key` of the last send in one place (a chat, for example).
/// The same content sent again soon is a retry and keeps its key, so a lost
/// answer does not store it twice. Later it is meant as a new send: a second
/// "Yes" in a chat must not be swallowed.
class RetryKey {
  static const keep = Duration(minutes: 2);
  Object? _content;
  String _key = '';
  DateTime _since = DateTime(0);

  String of(Object content, {DateTime? now}) {
    final at = now ?? DateTime.now();
    if (_content != content || at.difference(_since).abs() >= keep) {
      final random = Random.secure();
      _key = [
        for (var i = 0; i < 16; i++)
          random.nextInt(256).toRadixString(16).padLeft(2, '0')
      ].join();
      _content = content;
      _since = at;
    }
    return _key;
  }

  /// The server answered: the next send is a new one.
  void answered() => _content = null;
}
