// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../network/api_client.dart';

/// Whether this phone paints the frosted bottom bar in time. The blur costs a
/// good phone under a millisecond a frame, but with weak graphics it more than
/// doubles every frame (measured 2026-12-26: 25 to 64 ms), and a phone's
/// memory says nothing about its graphics. So the first moving frames are
/// timed, and a phone that keeps missing 60 a second gets plain glass.
abstract final class FrostGuard {
  static final inTime = ValueNotifier<bool>(true);

  /// One frame at 60 a second and a little more: a phone that is in time may
  /// still wait for its screen for a whole frame.
  static const _late = Duration(milliseconds: 18);

  /// Slow is [_tooMany] late frames among the last [_window], so that one
  /// heavy moment decides nothing. After [_enough] frames the phone is fine.
  static const _window = 30, _tooMany = 24, _enough = 600;

  /// A slow phone is remembered, so its next start is smooth from the first
  /// frame, and timed again after a week in case something else was the cause.
  static const storageKey = 'frost_slow_v1';
  static const _remembered = Duration(days: 7);

  static final _recent = <bool>[];
  static int _seen = 0;
  static bool _watching = false, _decided = false;

  static Future<void> load() async {
    try {
      final since =
          DateTime.tryParse(await SecureTokenStore().read(storageKey) ?? '');
      if (since != null &&
          DateTime.now().difference(since).abs() < _remembered) {
        _decided = true;
        _stop();
        inTime.value = false;
      }
    } catch (_) {/* Time it again. */}
  }

  /// Starts timing, once, when a frosted bar is on screen.
  static void watch() {
    if (_watching || _decided) return;
    _watching = true;
    SchedulerBinding.instance.addTimingsCallback(_timed);
  }

  static void _timed(List<FrameTiming> frames) {
    for (final frame in frames) {
      painted(frame.rasterDuration);
    }
  }

  @visibleForTesting
  static void painted(Duration time) {
    if (_decided) return;
    _recent.add(time > _late);
    if (_recent.length > _window) _recent.removeAt(0);
    if (_recent.where((late) => late).length >= _tooMany) {
      _decided = true;
      inTime.value = false;
      unawaited(SecureTokenStore()
          .write(storageKey, DateTime.now().toIso8601String())
          .catchError((Object _) {/* Timed again at the next start. */}));
    } else if (++_seen >= _enough) {
      _decided = true;
    }
    if (_decided) _stop();
  }

  static void _stop() {
    if (_watching) SchedulerBinding.instance.removeTimingsCallback(_timed);
    _watching = false;
    _recent.clear();
  }

  @visibleForTesting
  static void reset() {
    _stop();
    _seen = 0;
    _decided = false;
    inTime.value = true;
  }
}
