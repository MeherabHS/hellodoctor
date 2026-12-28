// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/push_registration.dart';

void main() {
  late bool allowed;
  late String? token;
  late List<String> sent;
  late List<Object> errors;
  late Future<void> Function(String) server;
  late PushRegistration registration;

  setUp(() {
    allowed = true;
    token = 'phone';
    sent = [];
    errors = [];
    server = (_) async {};
    registration = PushRegistration(
      allowed: () async => allowed,
      token: () async => token,
      send: (value) {
        sent.add(value);
        return server(value);
      },
      onError: (error, _) => errors.add(error),
    );
  });

  Future<void> resume(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  }

  testWidgets('a refused registration is tried again without a restart',
      (tester) async {
    server = (_) async => throw StateError('refused');
    await registration.attempt();
    expect(sent, ['phone']);
    expect(errors, isEmpty, reason: 'one failure is no fault yet');

    await tester.pump(const Duration(minutes: 1));
    expect(sent.length, 2, reason: 'first retry after a minute');
    await tester.pump(const Duration(minutes: 1));
    expect(sent.length, 2, reason: 'then it waits longer');

    server = (_) async {};
    await tester.pump(const Duration(minutes: 1));
    expect(sent.length, 3);
    await tester.pump(const Duration(hours: 2));
    await resume(tester);
    expect(sent.length, 3, reason: 'registered: nothing more is sent');
    expect(errors, isEmpty, reason: 'registered at the third try');
    registration.close();
  });

  testWidgets('a phone that stays without registration is reported once',
      (tester) async {
    server = (_) async => throw StateError('refused');
    await registration.attempt();
    await tester.pump(const Duration(minutes: 1));
    expect(errors, isEmpty);
    await tester.pump(const Duration(minutes: 2));
    expect(sent.length, 3);
    expect(errors.length, 1);
    await tester.pump(const Duration(hours: 2));
    expect(sent.length, greaterThan(6), reason: 'it keeps trying');
    expect(errors.length, 1);
    registration.close();
  });

  testWidgets('registers when notifications are allowed later', (tester) async {
    allowed = false;
    await registration.attempt();
    expect(sent, isEmpty);

    allowed = true;
    await resume(tester);
    expect(sent, ['phone']);
    registration.close();
  });

  testWidgets('a token that changes during a registration is sent too',
      (tester) async {
    final answer = Completer<void>();
    server = (value) => value == 'phone' ? answer.future : Future.value();
    final first = registration.attempt();
    await tester.pump();
    token = 'new-token';
    await registration.attempt();
    answer.complete();
    await first;
    expect(sent, ['phone', 'new-token']);
    registration.close();
  });

  testWidgets('a session renewed on the way is no reason to wait',
      (tester) async {
    server = (_) async {
      if (sent.length == 1) {
        throw const ApiException(409, 'Try again', code: 'SESSION_RENEWED');
      }
    };
    await registration.attempt();
    expect(sent, ['phone', 'phone']);
    expect(errors, isEmpty);
    await resume(tester);
    expect(sent.length, 2, reason: 'registered: nothing more is sent');
    registration.close();
  });

  testWidgets('coming back during a try that fails tries again at once',
      (tester) async {
    final answer = Completer<void>();
    server = (_) => sent.length == 1 ? answer.future : Future.value();
    final first = registration.attempt();
    await tester.pump();
    await resume(tester);
    answer.completeError(StateError('offline'));
    await first;
    expect(sent.length, 2);
    registration.close();
  });

  testWidgets('stops when the account signs out', (tester) async {
    server = (_) async => throw StateError('offline');
    await registration.attempt();
    registration.close();
    await tester.pump(const Duration(hours: 1));
    await resume(tester);
    await registration.attempt();
    expect(sent.length, 1);
  });
}
