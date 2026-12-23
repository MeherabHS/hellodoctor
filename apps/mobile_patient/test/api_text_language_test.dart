import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/api_text.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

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

// B9/B10 (bug audit 2026-12-22): the app's own failure texts, including the
// made-up "session was renewed" 409, were English in Kiswahili mode.
void main() {
  tearDown(() => ApiException.translate = null);

  test('failure texts follow the chosen language; English without a translator',
      () {
    const cases = [
      ApiException(500, ''),
      ApiException(401, ''),
      ApiException(403, ''),
      ApiException(404, ''),
      ApiException(413, ''),
      ApiException(429, ''),
      ApiException(null, 'The request timed out. Please retry.',
          clientKind: 'TIMEOUT'),
      ApiException(null, 'You appear to be offline.', clientKind: 'OFFLINE'),
      ApiException(409, 'Your session was renewed. Please retry this action.',
          code: 'SESSION_RENEWED'),
    ];
    final english = [for (final e in cases) e.userMessage];
    final sw = lookupAppLocalizations(const Locale('sw'));
    ApiException.translate = (text) => apiText(sw, text);
    for (var i = 0; i < cases.length; i++) {
      expect(cases[i].userMessage, isNot(english[i]), reason: '${cases[i]}');
    }
    expect(cases[1].userMessage, sw.callSessionExpired);
    expect(cases.last.userMessage, sw.apiSessionRenewed);
    // A server's own message for a 409/422 is still shown as sent.
    expect(const ApiException(422, 'Date of birth is required.').userMessage,
        'Date of birth is required.');
  });

  test('the made-up 409 after a session renewal carries its code', () async {
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    final refreshDio = Dio(dio.options.copyWith());
    final api =
        ApiClient(dio: dio, refreshDio: refreshDio, tokenStore: _Store());
    await api.saveTokens('a', 'r');
    dio.interceptors.add(InterceptorsWrapper(
        onRequest: (o, h) => h.reject(
            DioException(
                requestOptions: o,
                response: Response(requestOptions: o, statusCode: 401),
                type: DioExceptionType.badResponse),
            true)));
    refreshDio.interceptors.add(InterceptorsWrapper(
        onRequest: (o, h) => h.resolve(Response(requestOptions: o, data: {
              'data': {'access_token': 'a2', 'refresh_token': 'r2'}
            }))));
    await expectLater(
        api.post('/appointments/x/confirm'),
        throwsA(isA<ApiException>()
            .having((e) => e.code, 'code', 'SESSION_RENEWED')));
    api.dispose();
  });

  test('no answer at all is labelled by why', () async {
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1')),
        tokenStore: _Store());
    await expectLater(
        api.get('/health'),
        throwsA(isA<ApiException>()
            .having((e) => e.clientKind, 'clientKind', isNotNull)
            .having((e) => e.code, 'server code', isNull)));
    api.dispose();
  });
}
