import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';

class _Tokens implements TokenStore {
  _Tokens(this.values);
  final Map<String, String> values;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

/// A server whose answers a test can change while a page is open. The page,
/// its repository and what the app saves are the real ones.
class FakeServer {
  FakeServer({Map<String, String> tokens = const {}}) {
    final dio = Dio();
    api = ApiClient(dio: dio, tokenStore: _Tokens({...tokens}));
    dio.interceptors.clear();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) async {
      final path = o.path.replaceFirst(RegExp('^.*/api/v1'), '');
      asked.add('${o.method} $path');
      queries.add(o.queryParameters);
      bodies.add(o.data);
      final wait = hold;
      if (wait != null) await wait.future;
      if (lost) {
        h.reject(DioException(
            requestOptions: o, type: DioExceptionType.connectionError));
        return;
      }
      final key = answers.keys
          .where((k) => k == '${o.method} $path' || k == path)
          .firstOrNull;
      final answer = key == null ? null : answers[key];
      final value = answer is Function(Map<String, dynamic>)
          ? answer(o.queryParameters)
          : answer;
      if (key == null || value is int) {
        final status = value is int ? value : 404;
        h.reject(DioException(
            requestOptions: o,
            type: DioExceptionType.badResponse,
            response: Response(
                requestOptions: o,
                statusCode: status,
                data: {'success': false})));
        return;
      }
      h.resolve(Response(requestOptions: o, statusCode: 200, data: {
        'success': true,
        'data': value,
        'next_cursor': nextCursor?.call(o.queryParameters, value),
        'next_offset': nextOffset?.call(o.queryParameters, value),
        'total': value is List ? value.length : null,
      }));
    }));
    addTearDown(api.dispose);
  }

  late final ApiClient api;

  /// By path, or by method and path. A number answers with that error; a
  /// function gets the query.
  final answers = <String, Object?>{};
  final asked = <String>[];
  final queries = <Map<String, dynamic>>[];
  final bodies = <Object?>[];

  /// What a list says comes after it; nothing by default.
  Object? Function(Map<String, dynamic> query, Object? answer)? nextCursor,
      nextOffset;

  /// Requests wait for this one, as on a slow connection.
  Completer<void>? hold;

  /// Nothing reaches the server.
  bool lost = false;

  void slow() => hold = Completer<void>();
  void go() {
    hold?.complete();
    hold = null;
  }
}

final loadingSigns = find.byWidgetPredicate((w) =>
    w is CircularProgressIndicator ||
    w is LinearProgressIndicator ||
    '${w.runtimeType}'.startsWith('Skeleton'));

/// Lets [time] pass one frame at a time and checks each frame: [shown] is
/// always there (or what replaces it), and nothing says "loading".
Future<void> passes(WidgetTester tester, Duration time,
    {required bool Function() shown}) async {
  const frame = Duration(milliseconds: 100);
  for (var t = Duration.zero; t < time; t += frame) {
    await tester.pump(frame);
    expect(shown(), isTrue, reason: 'The page went empty after $t.');
    expect(loadingSigns, findsNothing, reason: 'Loading shown after $t.');
  }
}
