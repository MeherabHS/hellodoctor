import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/connectivity_service.dart';
import 'package:hellodoctor_mobile_patient/core/network/keep_fresh.dart';

class _Network implements Connectivity {
  final changes = StreamController<List<ConnectivityResult>>.broadcast();
  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => changes.stream;
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      [ConnectivityResult.wifi];
}

/// 2027-01-02: an open page still said "You are offline" up to a minute after
/// the internet was back, and went on asking while there was none.
void main() {
  testWidgets(
      'an open page asks nothing while offline, and at once when the '
      'connection returns', (tester) async {
    final network = _Network();
    ConnectivityService.current = ConnectivityService(network);
    addTearDown(() => ConnectivityService.current = null);
    var asked = 0;
    await tester.pumpWidget(MaterialApp(
        home: KeepFresh(
            refresh: () async => asked++, child: const SizedBox.shrink())));
    await tester.pump();
    final opened = asked;

    network.changes.add([ConnectivityResult.none]);
    await tester.pump();
    await tester.pump(const Duration(minutes: 5));
    expect(asked, opened);

    network.changes.add([ConnectivityResult.mobile]);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(asked, opened + 1);

    await tester.pump(const Duration(minutes: 1));
    expect(asked, opened + 2);
    await tester.pumpWidget(const SizedBox());
  });
}
