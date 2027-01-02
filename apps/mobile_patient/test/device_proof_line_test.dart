// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Android signs one request at a time and refuses the tenth waiting one
// (DeviceProof.kt: a line of eight behind the one being signed). A Doctor's
// Home that opened with a slow server sent more, and showed "Unable to reach
// AfyaMkononi" (2026-12-26).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/device_proof.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('hellodoctor/device_proof');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late int inPhone, most;
  late List<String> signed;
  late DeviceProofSigner signer;

  setUp(() {
    inPhone = most = 0;
    signed = [];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    signer = DeviceProofSigner();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final path = (call.arguments as Map)['path'] as String;
      if (inPhone >= 9) throw PlatformException(code: 'PROOF_BUSY');
      most = ++inPhone > most ? inPhone : most;
      // The one that never answers.
      if (path == '/lost') return Completer<String>().future;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      inPhone--;
      if (path == '/bad') throw PlatformException(code: 'PROOF_UNAVAILABLE');
      signed.add(path);
      return 'proof:$path';
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('thirty requests at once are all signed, in their order', () async {
    final paths = [for (var i = 0; i < 30; i++) '/p$i'];
    final proofs =
        await Future.wait([for (final p in paths) signer.sign('GET', p, 't')]);
    expect(proofs, [for (final p in paths) 'proof:$p']);
    expect(signed, paths);
    expect(most, 1);
  });

  test('one that fails tells its own request only', () async {
    final before = signer.sign('GET', '/a', 't');
    final bad = signer.sign('GET', '/bad', 't');
    // Another client of the app stands in the same line.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final other = DeviceProofSigner();
    debugDefaultTargetPlatformOverride = null;
    final after = other.sign('GET', '/b', 't');
    await expectLater(bad, throwsA(isA<PlatformException>()));
    expect(await before, 'proof:/a');
    expect(await after, 'proof:/b');
    expect(most, 1);
  });

  testWidgets('one that never comes back holds up the rest for 5 seconds',
      (tester) async {
    signer.sign('GET', '/lost', 't').ignore();
    String? next;
    unawaited(signer.sign('GET', '/next', 't').then((p) => next = p));
    await tester.pump(const Duration(seconds: 4));
    expect(next, isNull);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(next, 'proof:/next');
  });

  test('an iPhone proves its sign-in too', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(DeviceProofSigner().enabled, isTrue);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(DeviceProofSigner().enabled, isFalse);
  });
}
