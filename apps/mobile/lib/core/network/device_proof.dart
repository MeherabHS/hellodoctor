// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../time/server_clock.dart';

/// Native implementation signs with a nonexportable P-256 key: Android Keystore
/// (DeviceProof.kt) or the iPhone's Secure Enclave (DeviceProof.swift).
/// This is path-bound HelloDoctor proof, not a generic RFC 9449 implementation.
class DeviceProofSigner {
  DeviceProofSigner({bool enabled = true})
      : enabled = enabled &&
            !kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS);
  final bool enabled;
  static const _channel = MethodChannel('hellodoctor/device_proof');

  /// The phone signs one request after another and turns away whatever finds
  /// its short waiting line full. A Home that asks for ten things at once then
  /// said it could not reach the server (2026-12-26), so they queue up here.
  static Future<void> _line = Future<void>.value();

  Future<String?> sign(String method, String path, String binding) {
    if (!enabled) return Future.value();
    final turn = _line.then((_) => _sign(method, path, binding));
    // One that fails, or never comes back, does not hold up the next.
    _line = turn
        .then<void>((_) {})
        .timeout(const Duration(seconds: 5))
        .catchError((_) {});
    return turn;
  }

  Future<String> _sign(String method, String path, String binding) async {
    final proof = await _channel.invokeMethod<String>('sign', {
      'method': method.toUpperCase(),
      'path': path,
      'binding': binding,
      // The server decides what time it is, never the phone's own setting.
      'iat': ServerClock.now().millisecondsSinceEpoch ~/ 1000,
    });
    if (proof == null || proof.isEmpty) {
      throw StateError('Session proof unavailable. Please sign in again.');
    }
    return proof;
  }
}
