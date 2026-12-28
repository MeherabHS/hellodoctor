import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';

class _NoTokens implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

const _lost = 0;

/// Sends [bodies] one after the other to a server that answers each with the
/// matching entry of [answers] ([_lost]: no answer arrives), and returns the
/// key each one carried.
Future<List<String>> _keys(List<Object> bodies, List<int> answers,
    {String? code,
    String Function(int send)? path,
    Duration keep = const Duration(minutes: 5),
    bool takenBack = false}) async {
  final keys = <String>[];
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
  final api =
      ApiClient(dio: dio, tokenStore: _NoTokens(), keepUnanswered: keep);
  dio.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
    keys.add(request.headers['Idempotency-Key'] as String);
    final status = answers[keys.length - 1];
    if (status == _lost) {
      handler.reject(DioException(
          requestOptions: request, type: DioExceptionType.receiveTimeout));
      return;
    }
    final response = Response<dynamic>(
        requestOptions: request,
        statusCode: status,
        data: status < 300
            ? {'success': true}
            : {
                'error': {'code': code ?? 'ANY', 'message': 'No.'}
              });
    status < 300
        ? handler.resolve(response)
        : handler.reject(DioException(
            requestOptions: request,
            type: DioExceptionType.badResponse,
            response: response));
  }));
  for (var i = 0; i < bodies.length; i++) {
    try {
      await api.post(path?.call(i) ?? '/appointments/book',
          idempotent: true, data: bodies[i]);
    } on ApiException catch (_) {/* the answer under test */}
    if (takenBack) api.forgetUnansweredSends();
  }
  return keys;
}

void main() {
  const booking = {'slot_id': 'slot-1', 'modality': 'VIDEO'};

  test('a send whose answer was lost keeps its key until it is answered',
      () async {
    final keys = await _keys(List.filled(4, booking), [_lost, _lost, 201, 201]);
    expect(keys.sublist(0, 3).toSet(), hasLength(1));
    // Doing the same thing again on purpose is a new send.
    expect(keys[3], isNot(keys[0]));
  });

  test('the same words much later, or after taking it back, are a new send',
      () async {
    final later =
        await _keys(List.filled(2, booking), [_lost, 201], keep: Duration.zero);
    expect(later[1], isNot(later[0]));
    final again =
        await _keys(List.filled(2, booking), [_lost, 201], takenBack: true);
    expect(again[1], isNot(again[0]));
  });

  test('a server failure or a pause keeps the key', () async {
    for (final status in [401, 408, 429, 500, 503]) {
      final keys = await _keys(List.filled(2, booking), [status, 201]);
      expect(keys[1], keys[0], reason: 'after $status');
    }
  });

  test('a session renewed on the way keeps the key', () async {
    final keys = await _keys(List.filled(2, booking), [409, 201],
        code: 'SESSION_RENEWED');
    expect(keys[1], keys[0]);
  });

  test('a clear refusal ends the key', () async {
    for (final status in [403, 404, 409, 422]) {
      final keys = await _keys(List.filled(2, booking), [status, 201]);
      expect(keys[1], isNot(keys[0]), reason: 'after $status');
    }
  });

  test('other content or another address never shares a key', () async {
    final content = await _keys([
      booking,
      {'slot_id': 'slot-2', 'modality': 'VIDEO'},
    ], [
      _lost,
      201
    ]);
    expect(content[1], isNot(content[0]));

    final address = await _keys(List.filled(2, booking), [_lost, 201],
        path: (send) => '/chat/$send/messages');
    expect(address[1], isNot(address[0]));
  });

  test('photos are told apart by what is inside them', () async {
    Map<String, Object> photo(String middle) => {
          'files': [
            {'base64_content': '${'A' * 5000}$middle${'A' * 5000}'}
          ],
        };
    final keys = await _keys(
        [photo('one'), photo('one'), photo('two')], [_lost, _lost, 201]);
    expect(keys[1], keys[0]);
    expect(keys[2], isNot(keys[0]));
  });
}
