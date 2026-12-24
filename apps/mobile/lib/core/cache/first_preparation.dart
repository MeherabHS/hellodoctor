// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../network/api_client.dart';
import 'saved_content.dart';

/// Fetches what the main pages show, once: after the app was installed and
/// the first sign-in (product owner, 2026-12-24). From then on every page
/// opens with content on its very first visit too, and later starts download
/// nothing ahead of time; each page brings its own copy up to date.
///
/// One request at a time, so what the user opens meanwhile goes first. When
/// it is interrupted (no connection, a busy server) the next start of the app
/// goes on with it. Signing out wipes the copies, so the next account gets
/// its own preparation.
class FirstPreparation {
  FirstPreparation._();

  static const _done = 'first-preparation-1';

  /// The run in progress; a newer one (the next account) takes over.
  static Object? _current;

  /// Between two steps. The server counts requests per internet address, and
  /// what the user opens meanwhile must always fit.
  @visibleForTesting
  static Duration pause = const Duration(milliseconds: 700);

  /// [still] is asked before every step: false once the user signed out.
  static Future<void> run(List<Future<void> Function()> steps,
      {required bool Function() still}) async {
    if (!SavedContent.keeps) return;
    final me = _current = Object();
    bool go() => identical(me, _current) && still();
    try {
      if (await SavedContent.has(_done)) return;
      for (final step in steps) {
        await Future<void>.delayed(pause);
        if (!go()) return;
        try {
          await step();
        } on ApiException catch (e) {
          // This account may not see it, or it does not exist: go on.
          if (e.status != 403 && e.status != 404) return;
        }
      }
      if (go()) SavedContent.write(_done, true);
    } catch (_) {
      // Tried again at the next start.
    }
  }

  /// Larger pictures are fetched ahead only where data costs nothing.
  static Future<bool> onWifi() async {
    try {
      final now = await Connectivity().checkConnectivity();
      return now.contains(ConnectivityResult.wifi) ||
          now.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return false;
    }
  }
}
