// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// SHOWCASE ENTRY POINT, never the shipped app (tools/showcase/README.md).
// Runs the real app against the demo server on the same computer
// (tools/showcase/demo_server.py), already signed in as an invented person.
// Refuses to start against any other server. Video calls use a drawn
// stand-in, because a real call needs the paid video service.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/network/api_client.dart';
import '../core/video/agora_engine.dart';
import '../features/onboarding/account_onboarding_gate.dart'
    show onboardingSeenKey;
import '../main.dart' as app;
import 'showcase_call_engine.dart';

const _server = String.fromEnvironment('API_BASE_URL');

/// `DOCTOR` or `PEER`: the showcase installs this app once for each.
const _role = String.fromEnvironment('SHOWCASE_ROLE', defaultValue: 'DOCTOR');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!_server.startsWith('http://10.0.2.2:')) {
    runApp(const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: Text('The showcase runs in the emulator only.'))));
    return;
  }
  createCallEngine = () =>
      ShowcaseCallEngine(other: _role == 'PEER' ? 'Neema K.' : 'Amina Wanjiru');
  final store = SecureTokenStore();
  if (await store.read('access_token') == null) {
    const user = _role == 'PEER' ? 'user-brian' : 'user-grace';
    await store.write('access_token', showcaseToken(_role, user));
    await store.write('refresh_token', 'demo-refresh.$_role.$user');
    // The app only trusts a session that is bound to this phone.
    await store.write('device_bound', 'true');
    await store.write(onboardingSeenKey('doctor', 'user-grace'), '1');
    await store.write(onboardingSeenKey('peer', 'peer-brian'), '1');
  }
  app.main();
}

/// An unsigned token: only the demo server accepts it.
String showcaseToken(String role, String user) {
  String part(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part({
        'sub': user,
        'user_id': user,
        'role': role
      })}.demo';
}
