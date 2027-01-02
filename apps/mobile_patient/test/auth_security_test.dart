import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';

class MemoryStore implements TokenStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<void> clear() async =>
      values.removeWhere((key, _) => key != signOutsToTellKey);
}

/// Secure storage on a slow phone: the first read creates the storage key.
/// [hang] makes reads never answer.
class SlowStore extends MemoryStore {
  SlowStore({this.delay = Duration.zero, this.hang = false});
  final Duration delay;
  final bool hang;
  var _first = true;

  @override
  Future<String?> read(String key) async {
    if (hang) await Completer<void>().future;
    if (_first) {
      _first = false;
      await Future<void>.delayed(delay);
    }
    return values[key];
  }
}

void main() {
  test('refresh never automatically replays a clinical mutation', () async {
    final store = MemoryStore();
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    final refreshDio = Dio(dio.options.copyWith());
    final api = ApiClient(dio: dio, refreshDio: refreshDio, tokenStore: store);
    await api.saveTokens('patient-A', 'refresh-A');
    var sends = 0;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
      sends++;
      handler.reject(
        DioException(
          requestOptions: request,
          response: Response(requestOptions: request, statusCode: 401),
          type: DioExceptionType.badResponse,
        ),
        true,
      );
    }));
    refreshDio.interceptors
        .add(InterceptorsWrapper(onRequest: (request, handler) {
      handler.resolve(Response(requestOptions: request, data: {
        'data': {'access_token': 'renewed', 'refresh_token': 'renewed-refresh'}
      }));
    }));
    await expectLater(
      api.post('/appointments/a/confirm'),
      throwsA(isA<ApiException>().having((e) => e.status, 'status', 409)),
    );
    expect(sends, 1);
    expect(await api.read('access_token'), 'renewed');
    api.dispose();
  });

  test('a rejected old refresh does not sign out the new Patient', () async {
    final store = MemoryStore();
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    final refreshDio = Dio(dio.options.copyWith());
    final api = ApiClient(dio: dio, refreshDio: refreshDio, tokenStore: store);
    var expired = false;
    api.onSessionExpired = () => expired = true;
    await api.saveTokens('patient-A', 'refresh-A');
    final started = Completer<void>();
    final returned = Completer<void>();
    refreshDio.interceptors
        .add(InterceptorsWrapper(onRequest: (request, handler) async {
      started.complete();
      await returned.future;
      handler.reject(
        DioException(
          requestOptions: request,
          response: Response(requestOptions: request, statusCode: 401),
          type: DioExceptionType.badResponse,
        ),
      );
    }));
    final refresh = api.refreshSession();
    await started.future;
    await api.clearSession();
    await api.saveTokens('patient-B', 'refresh-B');
    returned.complete();
    await expectLater(refresh, throwsA(isA<ApiException>()));
    expect(await api.read('access_token'), 'patient-B');
    expect(expired, isFalse);
    api.dispose();
  });

  test('late protected response cannot cross an account switch', () async {
    final store = MemoryStore();
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    final api = ApiClient(dio: dio, tokenStore: store);
    await api.saveTokens('patient-A', 'refresh-A');
    final started = Completer<void>();
    final returned = Completer<void>();
    dio.interceptors
        .add(InterceptorsWrapper(onRequest: (request, handler) async {
      started.complete();
      await returned.future;
      handler.resolve(
          Response(requestOptions: request, data: {'data': 'Patient A data'}));
    }));
    final request = api.get('/patient/profile');
    await started.future;
    await api.clearSession();
    await api.saveTokens('patient-B', 'refresh-B');
    returned.complete();
    await expectLater(
      request,
      throwsA(isA<ApiException>().having((e) => e.status, 'status', 401)),
    );
    expect(await api.read('access_token'), 'patient-B');
    api.dispose();
  });

  test('tokens are persisted and clearSession removes both credentials',
      () async {
    final store = MemoryStore();
    final api = ApiClient(dio: Dio(), tokenStore: store);
    await api.saveTokens('access', 'refresh');
    expect(await api.read('access_token'), 'access');
    expect(await api.read('refresh_token'), 'refresh');
    await api.clearSession();
    expect(await api.read('access_token'), isNull);
    expect(await api.read('refresh_token'), isNull);
    api.dispose();
  });

  // EC-21 (edge cases 2027-01-01): "Log out" showed nothing for as long as the
  // server took, and closing the app meanwhile left the person signed in.
  group('signing out on a slow or broken network', () {
    late MemoryStore store;
    late List<String> told;
    late Future<Response<dynamic>> Function(RequestOptions request) server;

    ApiClient app() {
      final refreshDio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
      refreshDio.interceptors
          .add(InterceptorsWrapper(onRequest: (request, handler) async {
        if (request.path == '/auth/logout') {
          told.add((request.data as Map)['refresh_token'] as String);
        }
        try {
          handler.resolve(await server(request));
        } on DioException catch (e) {
          handler.reject(e);
        }
      }));
      return ApiClient(
          dio: Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1')),
          refreshDio: refreshDio,
          tokenStore: store);
    }

    Response<dynamic> yes(RequestOptions request) =>
        Response(requestOptions: request, statusCode: 200, data: {
          'success': true,
          'data': {'logged_out': true}
        });
    Never no(RequestOptions request, [int? status, Object? data]) =>
        throw DioException(
            requestOptions: request,
            response: status == null
                ? null
                : Response(
                    requestOptions: request, statusCode: status, data: data));

    setUp(() {
      store = MemoryStore();
      told = [];
      server = (request) async => yes(request);
    });

    test('the person is signed out before the server has answered', () async {
      final answer = Completer<void>();
      server = (request) async {
        await answer.future;
        return yes(request);
      };
      final api = app();
      await api.saveTokens('access', 'refresh');
      final auth = AuthCubit(api);
      await auth.logout();
      expect(auth.state, isA<SignedOut>());
      expect(store.values.keys, [signOutsToTellKey]);
      answer.complete();
      await auth.confirmSignOuts();
      expect(told, ['refresh']);
      expect(store.values, isEmpty);
      expect((auth.state as SignedOut).notice, isNull);
      await auth.close();
      api.dispose();
    });

    test('a sign-out nobody heard is told at the next start, once', () async {
      server = (request) async => no(request);
      var api = app();
      await api.saveTokens('access', 'refresh');
      await api.endSession();
      expect(await api.tellSignOuts(), isFalse);
      api.dispose();
      // The app was closed. Another account signs in later on the same phone.
      server = (request) async => yes(request);
      api = app();
      await api.saveTokens('access-B', 'refresh-B');
      await api.tellSignOuts();
      await api.tellSignOuts();
      expect(told, ['refresh', 'refresh']);
      expect(store.values.containsKey(signOutsToTellKey), isFalse);
      expect(await api.read('refresh_token'), 'refresh-B');
      api.dispose();
    });

    for (final (name, status, data, kept) in [
      ('a Wi-Fi sign-in page', 200, '<html>', true),
      ('a busy server', 429, {'error': {}}, true),
      ('a failing server', 503, {'error': {}}, true),
      ('a session the server no longer knows', 401, {'error': {}}, false),
    ]) {
      test('$name ${kept ? 'is no answer' : 'is an answer'}', () async {
        server = (request) async => status == 200
            ? Response(requestOptions: request, statusCode: 200, data: data)
            : no(request, status, data);
        final api = app();
        await api.saveTokens('access', 'refresh');
        await api.endSession();
        expect(await api.tellSignOuts(), !kept);
        expect(store.values.containsKey(signOutsToTellKey), kept);
        api.dispose();
      });
    }

    test('a renewal under way ends the session it has just renewed', () async {
      final answer = Completer<void>();
      server = (request) async {
        if (request.path != '/auth/refresh') return yes(request);
        await answer.future;
        return Response(requestOptions: request, statusCode: 200, data: {
          'data': {'access_token': 'renewed', 'refresh_token': 'renewed-R'}
        });
      };
      final api = app();
      await api.saveTokens('access', 'refresh');
      final renewal = api.refreshSession();
      unawaited(renewal.catchError((_) {}));
      await pumpEventQueue();
      await api.endSession();
      final telling = api.tellSignOuts();
      answer.complete();
      await telling;
      expect(told, ['renewed-R']);
      expect(store.values, isEmpty);
      api.dispose();
    });
  });

  test('logout clears local credentials when the server is offline', () async {
    final store = MemoryStore();
    final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1'));
    final api = ApiClient(dio: dio, tokenStore: store);
    await api.saveTokens('access', 'refresh');
    final auth = AuthCubit(api);
    await auth.logout();
    expect(auth.state, isA<SignedOut>());
    // The server is told as soon as it can be reached (EC-21), and until then
    // the sign-in screen says so.
    await auth.confirmSignOuts();
    expect((auth.state as SignedOut).notice, contains('does not know yet'));
    expect(store.values[signOutsToTellKey], jsonEncode(['refresh']));
    expect(await api.read('access_token'), isNull);
    expect(await api.read('refresh_token'), isNull);
    await auth.close();
    api.dispose();
  });

  test('offline startup keeps a secure session for cached read-only data',
      () async {
    final store = MemoryStore();
    final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1'));
    final api = ApiClient(dio: dio, tokenStore: store);
    await api.saveTokens('access', 'refresh');
    final auth = AuthCubit(api);
    await auth.restore();
    expect(auth.state, isA<SignedIn>());
    await auth.close();
    api.dispose();
  });

  test('a slow session refresh at startup does not sign the patient out',
      () async {
    final store = MemoryStore();
    final refreshDio = Dio(BaseOptions(baseUrl: 'http://refresh.test'));
    final never = Completer<void>();
    // The refresh request stalls past restore()'s 8-second limit, as on a
    // slow network or a busy device-proof signer.
    refreshDio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) async {
      await never.future;
    }));
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://refresh.test')),
        refreshDio: refreshDio,
        tokenStore: store);
    await api.saveTokens('access', 'refresh');
    final auth = AuthCubit(api);
    await auth.restore();
    expect(auth.state, isA<SignedIn>());
    expect(await api.read('refresh_token'), 'refresh');
    await auth.close();
    api.dispose();
  }, timeout: const Timeout(Duration(seconds: 30)));

  // Found on the emulator (2026-12-22): a first launch whose storage read took
  // over 4 seconds counted as signed in, and a new patient saw the signed-in
  // tour without an account.
  test('a slow first storage read with no session ends signed out', () async {
    final store = SlowStore(delay: const Duration(milliseconds: 4500));
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1')),
        tokenStore: store);
    final auth = AuthCubit(api);
    await auth.restore();
    expect(auth.state, isA<SignedOut>());
    await auth.close();
    api.dispose();
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a slow first storage read still restores a stored session', () async {
    final store = SlowStore(delay: const Duration(milliseconds: 4500));
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1')),
        refreshDio: Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1')),
        tokenStore: store);
    await api.saveTokens('access', 'refresh');
    final auth = AuthCubit(api);
    await auth.restore();
    // Offline: the stored session is kept, as before.
    expect(auth.state, isA<SignedIn>());
    await auth.close();
    api.dispose();
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('storage that never answers shows sign-in and deletes nothing',
      () async {
    final store = SlowStore(hang: true)
      ..values['access_token'] = 'access'
      ..values['refresh_token'] = 'refresh';
    final api = ApiClient(dio: Dio(), tokenStore: store);
    final auth =
        AuthCubit(api, storageReadLimit: const Duration(milliseconds: 100));
    await auth.restore();
    expect(auth.state, isA<SignedOut>());
    expect(
        store.values, {'access_token': 'access', 'refresh_token': 'refresh'});
    await auth.close();
    api.dispose();
  });

  // B8 (bug audit 2026-12-22): when the retry after a good refresh failed
  // (offline, server error), the patient was told the session had expired.
  test('a failed retry after a good refresh reports its own error', () async {
    final store = MemoryStore();
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    final refreshDio = Dio(dio.options.copyWith());
    final api = ApiClient(dio: dio, refreshDio: refreshDio, tokenStore: store);
    var expired = false;
    api.onSessionExpired = () => expired = true;
    await api.saveTokens('patient-A', 'refresh-A');
    dio.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
      final retry = request.extra['retried'] == true;
      handler.reject(
        DioException(
          requestOptions: request,
          response:
              Response(requestOptions: request, statusCode: retry ? 503 : 401),
          type: DioExceptionType.badResponse,
        ),
        true,
      );
    }));
    refreshDio.interceptors
        .add(InterceptorsWrapper(onRequest: (request, handler) {
      handler.resolve(Response(requestOptions: request, data: {
        'data': {'access_token': 'renewed', 'refresh_token': 'renewed-refresh'}
      }));
    }));
    await expectLater(
      api.get('/notifications'),
      throwsA(isA<ApiException>().having((e) => e.status, 'status', 503)),
    );
    expect(expired, isFalse);
    expect(await api.read('access_token'), 'renewed');
    api.dispose();
  });

  // B2 (bug audit 2026-12-22): at start-up a server error, rate limiting, a
  // redirect or a Wi-Fi sign-in page signed a valid session out and wiped the
  // cache. Only a rejection may do that.
  group('start-up refresh answers', () {
    Future<(AuthState, String?, bool)> restoreWith(
        void Function(RequestOptions, RequestInterceptorHandler) answer) async {
      final store = MemoryStore();
      final refreshDio = Dio(BaseOptions(baseUrl: 'http://refresh.test'));
      refreshDio.interceptors
          .add(InterceptorsWrapper(onRequest: (o, h) => answer(o, h)));
      final api = ApiClient(
          dio: Dio(BaseOptions(baseUrl: 'http://refresh.test')),
          refreshDio: refreshDio,
          tokenStore: store);
      await api.saveTokens('access', 'refresh');
      final auth = AuthCubit(api);
      var expired = false;
      final previous = api.onSessionExpired;
      api.onSessionExpired = () {
        expired = true;
        previous?.call();
      };
      await auth.restore();
      final result = (auth.state, await api.read('refresh_token'), expired);
      await auth.close();
      api.dispose();
      return result;
    }

    void Function(RequestOptions, RequestInterceptorHandler) status(int code) =>
        (o, h) => h.reject(DioException(
            requestOptions: o,
            response: Response(requestOptions: o, statusCode: code),
            type: DioExceptionType.badResponse));

    for (final code in [500, 502, 503, 429, 302]) {
      test('$code keeps the session and its tokens', () async {
        final (state, refresh, expired) = await restoreWith(status(code));
        expect(state, isA<SignedIn>());
        expect(refresh, 'refresh');
        expect(expired, isFalse);
      });
    }

    test('an HTML page (Wi-Fi sign-in) keeps the session and its tokens',
        () async {
      final (state, refresh, expired) = await restoreWith((o, h) => h.resolve(
          Response(
              requestOptions: o,
              statusCode: 200,
              data: '<html>Sign in to the Wi-Fi</html>')));
      expect(state, isA<SignedIn>());
      expect(refresh, 'refresh');
      expect(expired, isFalse);
    });

    for (final code in [401, 403]) {
      test('$code still signs out and removes the tokens', () async {
        final (state, refresh, expired) = await restoreWith(status(code));
        expect(state, isA<SignedOut>());
        expect(refresh, isNull);
        expect(expired, isTrue);
      });
    }

    test('a good answer stores the new tokens once', () async {
      final (state, refresh, _) = await restoreWith((o, h) =>
          h.resolve(Response(requestOptions: o, statusCode: 200, data: {
            'success': true,
            'data': {'access_token': 'access-2', 'refresh_token': 'refresh-2'}
          })));
      expect(state, isA<SignedIn>());
      expect(refresh, 'refresh-2');
    });
  });

  // A renewal that is not needed is one more answer a weak network can lose
  // (2026-12-28).
  group('returning to the app', () {
    for (final (name, left, renews) in [
      ('a token with time left is kept', 10, false),
      ('one that ends within two minutes is renewed', 1, true),
      ('one that ran out is renewed', -5, true),
    ]) {
      test(name, () async {
        final refreshDio = Dio(BaseOptions(baseUrl: 'http://refresh.test'));
        var asked = 0;
        refreshDio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
          asked++;
          h.resolve(Response(requestOptions: o, statusCode: 200, data: {
            'data': {'access_token': 'new', 'refresh_token': 'new-refresh'}
          }));
        }));
        final api = ApiClient(
            dio: Dio(BaseOptions(baseUrl: 'http://refresh.test')),
            refreshDio: refreshDio,
            tokenStore: MemoryStore());
        final ends = DateTime.now().add(Duration(minutes: left));
        final claims = base64Url.encode(utf8
            .encode(jsonEncode({'exp': ends.millisecondsSinceEpoch ~/ 1000})));
        await api.saveTokens('h.$claims.s', 'refresh');
        await api.renewIfDue();
        expect(asked, renews ? 1 : 0);
        expect(await api.read('refresh_token'),
            renews ? 'new-refresh' : 'refresh');
        api.dispose();
      });
    }

    test('an answer that never comes keeps the session for the next try',
        () async {
      final refreshDio = Dio(BaseOptions(baseUrl: 'http://refresh.test'));
      refreshDio.interceptors.add(InterceptorsWrapper(
          onRequest: (o, h) => h.reject(DioException(
              requestOptions: o, type: DioExceptionType.receiveTimeout))));
      final api = ApiClient(
          dio: Dio(BaseOptions(baseUrl: 'http://refresh.test')),
          refreshDio: refreshDio,
          tokenStore: MemoryStore());
      var expired = false;
      api.onSessionExpired = () => expired = true;
      await api.saveTokens('access', 'refresh');
      await expectLater(api.renewIfDue(), throwsA(anything));
      expect(await api.read('refresh_token'), 'refresh');
      expect(expired, isFalse);
      api.dispose();
    });
  });
}
