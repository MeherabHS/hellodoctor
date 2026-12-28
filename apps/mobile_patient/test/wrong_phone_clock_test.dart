// A phone set to the wrong time could not sign in, and lost its session: the
// signature on each request carried the phone's own time and the server
// refused it (2026-12-28). The server's time decides now, as for deadlines.
import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/device_proof.dart';
import 'package:hellodoctor_mobile_patient/core/time/server_clock.dart';

class _Store implements TokenStore {
  final values = {
    'device_bound': 'true',
    'access_token': 'access-1',
    'refresh_token': 'refresh-1',
  };
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

/// Answers as the real server does: a signature more than 5 seconds ahead of
/// its clock, or more than 60 behind, is refused before anything else.
class _Server implements HttpClientAdapter {
  _Server(this.ahead);

  /// How far the server's clock is ahead of this phone's.
  final Duration ahead;
  final accepted = <String>[], refused = <String>[];
  String? code;
  bool refuseAll = false;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final now = DateTime.now().toUtc().add(ahead);
    final signed = int.parse('${options.headers['X-Device-Proof']}');
    final late = now.millisecondsSinceEpoch ~/ 1000 - signed;
    if (refuseAll || late < -5 || late > 60) {
      refused.add(options.path);
      return _answer(now, 401, {
        'error': {
          'code': 'UNAUTHORIZED',
          'message': 'Session proof is invalid. Please sign in again.'
        }
      });
    }
    accepted.add(options.path);
    if (code != null && (options.data as Map)['otp_code'] != code) {
      return _answer(now, 401, {
        'error': {
          'code': 'UNAUTHORIZED',
          'message': 'Incorrect verification code.'
        }
      });
    }
    return _answer(now, 200, {
      'data': {
        'device_bound': true,
        'access_token': 'access-2',
        'refresh_token': 'refresh-2',
      }
    });
  }

  ResponseBody _answer(DateTime now, int status, Object body) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
        'date': [HttpDate.format(now)],
      });

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('hellodoctor/device_proof');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Store store;
  late int signedOut;

  setUp(() {
    ServerClock.set(Duration.zero);
    store = _Store();
    signedOut = 0;
    // The phone's part: signs exactly the time it is given.
    messenger.setMockMethodCallHandler(
        channel, (call) async => '${(call.arguments as Map)['iat']}');
  });
  tearDown(() {
    ServerClock.set(Duration.zero);
    messenger.setMockMethodCallHandler(channel, null);
  });

  ApiClient connect(_Server server) {
    Dio dio() => Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'))
      ..httpClientAdapter = server;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final signer = DeviceProofSigner();
    debugDefaultTargetPlatformOverride = null;
    return ApiClient(
        dio: dio(), refreshDio: dio(), tokenStore: store, proofSigner: signer)
      ..onSessionExpired = () => signedOut++;
  }

  const clocks = {
    'ten seconds fast': Duration(seconds: -10),
    'three hours fast': Duration(hours: -3),
    'two minutes slow': Duration(minutes: 2),
    'a day slow': Duration(days: 1),
  };
  for (final MapEntry(key: name, value: ahead) in clocks.entries) {
    test('a phone $name signs in, reads and stays signed in', () async {
      final server = _Server(ahead)..code = '482913';
      final api = connect(server);
      await api.post('/auth/patient/verify-otp',
          data: {'session_token': 's', 'otp_code': '482913'});
      server.code = null;
      await api.get('/things');
      await api.post('/things', data: {'a': 1});
      await api.refreshSession();
      // Only the very first request had to learn the time.
      expect(server.refused, ['/auth/patient/verify-otp']);
      expect(server.accepted,
          ['/auth/patient/verify-otp', '/things', '/things', '/auth/refresh']);
      expect(store.values['refresh_token'], 'refresh-2');
      expect(signedOut, 0);
    });
  }

  test('a session is renewed at the first start with a wrong clock', () async {
    final server = _Server(const Duration(hours: -3));
    await connect(server).refreshSession();
    expect(server.refused, ['/auth/refresh']);
    expect(store.values['access_token'], 'access-2');
    expect(signedOut, 0);
  });

  test('a right clock is never sent twice', () async {
    final server = _Server(Duration.zero);
    await connect(server).get('/things');
    expect(server.refused, isEmpty);
    expect(server.accepted, ['/things']);
  });

  test('a wrong code is not tried twice', () async {
    final server = _Server(Duration.zero)..code = '482913';
    final sent = connect(server).post('/auth/patient/verify-otp',
        data: {'session_token': 's', 'otp_code': '000000'});
    await expectLater(sent, throwsA(isA<ApiException>()));
    expect(server.accepted, ['/auth/patient/verify-otp']);
  });

  test('an answer that took minutes to arrive does not move a right clock', () {
    final arrived = DateTime.now().toUtc();
    final sent = arrived.subtract(const Duration(minutes: 3));
    final written = HttpDate.format(sent.add(const Duration(seconds: 2)));
    ServerClock.observe(written, sentAt: sent, receivedAt: arrived);
    final off = ServerClock.now().difference(DateTime.now().toUtc());
    expect(off.inSeconds.abs(), lessThan(2));
  });

  test('a clock set to another time while the app runs is noticed', () async {
    // Learned while the phone was an hour slow; now it is right.
    ServerClock.set(const Duration(hours: 1));
    final server = _Server(Duration.zero);
    final api = connect(server);
    await api.get('/things');
    await api.get('/others');
    expect(server.refused, ['/things']);
    expect(server.accepted, ['/things', '/others']);
    expect(signedOut, 0);
  });

  test('a signature the server goes on refusing is sent once more only',
      () async {
    final server = _Server(Duration.zero)..refuseAll = true;
    final sent = connect(server).post('/auth/patient/verify-otp',
        data: {'session_token': 's', 'otp_code': '482913'});
    await expectLater(sent, throwsA(isA<ApiException>()));
    expect(server.refused, hasLength(2));
  });
}
