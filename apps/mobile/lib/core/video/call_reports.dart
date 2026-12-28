// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../network/api_client.dart';

/// Sends what a call reports ("joined", "left") in order and with a few more
/// tries. The server decides from it whether a consultation took place and
/// whether the doctor is in the room, so a short gap in the connection must
/// not lose it. The call itself never waits for this.
class CallReports {
  static const _waits = [2, 5, 15, 30];
  Future<void>? _last;

  Future<void> send(Future<void> Function() post,
          void Function(Object error, StackTrace stack) lost) =>
      _last = _last?.then((_) => _try(post, lost)) ?? _try(post, lost);

  Future<void> _try(Future<void> Function() post,
      void Function(Object error, StackTrace stack) lost) async {
    for (var tries = 0;; tries++) {
      try {
        return await post();
      } catch (error, stack) {
        if (tries == _waits.length || !_mayWorkLater(error)) {
          return lost(error, stack);
        }
      }
      await Future<void>.delayed(Duration(seconds: _waits[tries]));
    }
  }

  static bool _mayWorkLater(Object error) =>
      error is ApiException &&
      (error.status == null ||
          error.status! >= 500 ||
          error.status == 408 ||
          error.status == 429 ||
          error.code == 'SESSION_RENEWED');
}
