// Bug audit Care L11 (2026-12-22): resending a peer chat message after its
// answer was lost used a new idempotency key, so the server stored it twice.
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';

class _MemoryStore implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

void main() {
  test('a resend after a lost answer reuses the same key', () async {
    final keys = <String?>[];
    var calls = 0;
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      keys.add(r.headers['Idempotency-Key']?.toString());
      calls++;
      if (calls == 1) {
        // The message reached the server but the answer was lost.
        h.reject(DioException(
            requestOptions: r, type: DioExceptionType.receiveTimeout));
        return;
      }
      h.resolve(Response(requestOptions: r, statusCode: 201, data: {
        'success': true,
        'data': {
          'id': 'm1',
          'sender_id': 'peer-user',
          'content': 'See you at 3',
          'sent_at': '2026-12-23T10:00:00Z',
        }
      }));
    }));
    final repo =
        PeerRepository(ApiClient(dio: dio, tokenStore: _MemoryStore()));
    await expectLater(repo.send('chat-1', 'See you at 3'), throwsA(anything));
    await repo.send('chat-1', 'See you at 3');
    expect(keys, hasLength(2));
    expect(keys.first, isNotNull);
    expect(keys.last, keys.first);
  });
}
