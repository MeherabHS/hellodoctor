// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// The app opens on the stored session while the server renews it (product
// owner, 2026-12-26: speed). On a slow network it used to wait for the answer.
import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';

class _Store implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

String _token(String account, {required Duration ends}) {
  String part(Map<String, Object> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part({
        'sub': account,
        'role': 'PEER',
        'exp': DateTime.now().add(ends).millisecondsSinceEpoch ~/ 1000,
      })}.x';
}

final _old = _token('a', ends: const Duration(minutes: -40));
final _new = _token('a', ends: const Duration(minutes: 15));

/// The app and a server whose answer to the renewal the test decides.
class _World {
  _World({String? access, Duration? signedInAgo = const Duration(days: 1)}) {
    store.values.addAll({
      'access_token': access ?? _old,
      'refresh_token': 'refresh-a',
      if (signedInAgo != null)
        ApiClient.signedInAtKey:
            DateTime.now().subtract(signedInAgo).toUtc().toIso8601String(),
    });
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    final refreshDio = Dio(dio.options.copyWith());
    api = ApiClient(dio: dio, refreshDio: refreshDio, tokenStore: store);
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      sent.add('${r.method} ${r.path} ${r.headers['Authorization']}');
      h.resolve(Response(requestOptions: r, statusCode: 200, data: {
        'success': true,
        'data': {'ok': true}
      }));
    }));
    refreshDio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) async {
      renewals++;
      final (status, body) = await answer.future;
      final response =
          Response<dynamic>(requestOptions: r, statusCode: status, data: body);
      status == 200
          ? h.resolve(response)
          : h.reject(DioException(
              requestOptions: r,
              response: response,
              type: DioExceptionType.badResponse));
    }));
    auth = AuthCubit(api);
  }
  final store = _Store();
  final sent = <String>[];
  final answer = Completer<(int, Object)>();
  var renewals = 0;
  late final ApiClient api;
  late final AuthCubit auth;

  void renew() => answer.complete((
        200,
        {
          'data': {'access_token': _new, 'refresh_token': 'refresh-b'}
        }
      ));
  void refuse(int status) => answer.complete((
        status,
        {
          'error': {'code': 'X', 'message': 'no'}
        }
      ));

  Future<void> close() async {
    await auth.close();
    api.dispose();
  }
}

/// Everything that can happen without the server's answer.
/// Lets everything under way take its next steps. Counted in turns, not in
/// time: on a busy computer 20 ms passed before the first step was through.
Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  test('the app is open before the server has answered', () async {
    final w = _World();
    final restoring = w.auth.restore();
    expect(w.auth.state, isA<SessionRestoring>());
    await _settle();
    expect(w.auth.state, isA<SignedIn>());
    expect((w.auth.state as SignedIn).isPeer, isTrue);
    expect(w.renewals, 1, reason: 'the renewal is under way');
    w.renew();
    await restoring;
    expect(w.auth.state, isA<SignedIn>());
    expect(w.store.values['access_token'], _new);
    expect(w.store.values['refresh_token'], 'refresh-b');
    await w.close();
  });

  test('what the pages ask meanwhile goes out once, with the new token',
      () async {
    final w = _World();
    final restoring = w.auth.restore();
    await _settle();
    final read = w.api.get('/notifications');
    final write = w.api.post('/chat/x', data: {'t': 1}, idempotent: true);
    await _settle();
    expect(w.sent, isEmpty, reason: 'the server would refuse the old token');
    w.renew();
    await Future.wait([restoring, read, write]);
    expect(w.sent, [
      'GET /notifications Bearer $_new',
      'POST /chat/x Bearer $_new',
    ]);
    expect(w.renewals, 1);
    await w.close();
  });

  test('a token that is still good does not wait', () async {
    final good = _token('a', ends: const Duration(minutes: 5));
    final w = _World(access: good);
    final restoring = w.auth.restore();
    await _settle();
    await w.api.get('/notifications');
    expect(w.sent, ['GET /notifications Bearer $good']);
    w.renew();
    await restoring;
    await w.close();
  });

  for (final status in [400, 401, 403, 404, 422]) {
    test('a session the server rejects with $status ends, and nothing is sent',
        () async {
      final w = _World();
      final restoring = w.auth.restore();
      await _settle();
      Object? failure;
      final read = w.api
          .get('/notifications')
          .then<void>((_) {}, onError: (Object e) => failure = e);
      w.refuse(status);
      await restoring;
      await read;
      expect(w.auth.state, isA<SignedOut>());
      expect(w.store.values, isEmpty);
      if (status == 401 || status == 403) {
        expect(failure, isA<ApiException>());
        expect(w.sent, isEmpty);
      }
      await w.close();
    });
  }

  for (final status in [302, 408, 429, 500, 503]) {
    test('$status says nothing about the session', () async {
      final w = _World();
      final restoring = w.auth.restore();
      await _settle();
      w.refuse(status);
      await restoring;
      expect(w.auth.state, isA<SignedIn>());
      expect(w.store.values['refresh_token'], 'refresh-a');
      await w.close();
    });
  }

  test('a Wi-Fi sign-in page in place of the answer keeps the session',
      () async {
    final w = _World();
    final restoring = w.auth.restore();
    await _settle();
    w.answer.complete((200, '<html>Welcome to our Wi-Fi</html>'));
    await restoring;
    expect(w.auth.state, isA<SignedIn>());
    expect(w.store.values['refresh_token'], 'refresh-a');
    await w.close();
  });

  testWidgets('with no answer at all the app stays open, and its requests go',
      (tester) async {
    final w = _World();
    final restoring = w.auth.restore();
    await tester.pump(const Duration(milliseconds: 20));
    expect(w.auth.state, isA<SignedIn>());
    final read = w.api.get('/notifications');
    await tester.pump(const Duration(seconds: 7));
    expect(w.sent, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    await restoring;
    await read;
    expect(w.sent, hasLength(1));
    expect(w.auth.state, isA<SignedIn>());
    await w.close();
  });

  for (final (why, world) in [
    (
      'the server has ended after a week',
      () => _World(signedInAgo: const Duration(days: 7, minutes: 1))
    ),
    ('of unknown age', () => _World(signedInAgo: null)),
    (
      'from the future (a wrong clock)',
      () => _World(signedInAgo: const Duration(days: -2))
    ),
    ('that cannot be read', () => _World(access: 'opaque')),
  ]) {
    test('a session $why is asked about first', () async {
      final w = world();
      final seen = <AuthState>[];
      final listening = w.auth.stream.listen(seen.add);
      final restoring = w.auth.restore();
      await _settle();
      expect(w.auth.state, isA<SessionRestoring>());
      w.refuse(401);
      await restoring;
      await _settle();
      expect(w.auth.state, isA<SignedOut>());
      expect(seen.whereType<SignedIn>(), isEmpty,
          reason: 'its pages never show');
      await listening.cancel();
      await w.close();
    });
  }

  for (final (name, late) in [
    ('rejection', (_World w) => w.refuse(401)),
    ('other refusal', (_World w) => w.refuse(422)),
    ('success', (_World w) => w.renew()),
  ]) {
    test('a late $name never reaches the next account', () async {
      final w = _World(access: _token('a', ends: const Duration(minutes: 5)));
      final restoring = w.auth.restore();
      await _settle();
      await w.auth.logout();
      expect(w.auth.state, isA<SignedOut>());
      expect(w.store.values, isEmpty);
      final next = _token('b', ends: const Duration(minutes: 15));
      await w.api.saveTokens(next, 'refresh-next');
      late(w);
      await restoring;
      await _settle();
      expect(w.store.values['access_token'], next);
      expect(w.store.values['refresh_token'], 'refresh-next');
      expect(w.auth.state, isA<SignedOut>(), reason: 'as the test left it');
      await w.close();
    });
  }

  test('signing in notes the time, signing out forgets it', () async {
    final w = _World(signedInAgo: null);
    expect(await w.api.mayOpenStoredSession(), isFalse);
    await w.api.saveTokens(_new, 'refresh-n');
    expect(await w.api.mayOpenStoredSession(), isTrue);
    await w.api.clearSession();
    expect(w.store.values, isEmpty);
    expect(await w.api.mayOpenStoredSession(), isFalse);
    await w.close();
  });
}
