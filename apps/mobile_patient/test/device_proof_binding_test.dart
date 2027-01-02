// The device proof must be signed for the same access token the request
// carries. A token refresh finishing between the two reads made them differ
// and the server refused the request (product owner, 2026-12-23: a profile
// photo upload failed on the first try).
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/device_proof.dart';

/// A device-bound session whose access token differs on every read, as if
/// refreshes keep landing.
class _RefreshingStore implements TokenStore {
  var _reads = 0;
  @override
  Future<String?> read(String key) async => switch (key) {
        'device_bound' => 'true',
        'access_token' => 'token-${++_reads}',
        _ => null,
      };
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

class _Signer extends DeviceProofSigner {
  @override
  bool get enabled => true;
  @override
  Future<String?> sign(String method, String path, String binding) async =>
      'proof-for:$binding';
}

class _Capture implements HttpClientAdapter {
  RequestOptions? last;
  String answer = '{}';
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    last = options;
    return ResponseBody.fromString(answer, 200, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('the proof is signed for the token the request carries', () async {
    final adapter = _Capture();
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'))
      ..httpClientAdapter = adapter;
    final api = ApiClient(
        dio: dio, tokenStore: _RefreshingStore(), proofSigner: _Signer());
    await api.get('/patients/me');
    final headers = adapter.last!.headers;
    final bearer = headers['Authorization'] as String;
    final token = bearer.substring('Bearer '.length);
    expect(headers['X-Device-Proof'], 'proof-for:$token');
  });

  // Every Android phone threw the answer to a right reset code away, and the
  // code was used up (2027-01-01): it signs nobody in, so it names no phone.
  test('a right reset code goes on; a sign-in still has to name this phone',
      () async {
    final adapter = _Capture()
      ..answer = '{"data":{"reset_authorization":"right","expires_in":600}}';
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'))
          ..httpClientAdapter = adapter,
        tokenStore: _RefreshingStore(),
        proofSigner: _Signer());
    final answer = await api.post('/auth/password-reset/verify-otp',
        data: {'email': 'a@example.test', 'otp_code': '246810'});
    expect(answer.data['data']['reset_authorization'], 'right');

    adapter.answer = '{"data":{"access_token":"a","refresh_token":"r"}}';
    await expectLater(
        api.post('/auth/patient/verify-otp',
            data: {'session_token': 't', 'otp_code': '246810'}),
        throwsA(isA<ApiException>()));
  });
}
