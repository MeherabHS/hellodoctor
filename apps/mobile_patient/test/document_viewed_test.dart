import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/cache/offline_documents.dart';
import 'package:hellodoctor_mobile_patient/core/cache/patient_cache_store.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/vault/vault_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/vault/vault_repository.dart';

class _MemoryStore implements TokenStore {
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

/// Writes down what the server is asked; [down] answers nothing at all.
class _Server extends Interceptor {
  final asked = <String>[];
  final told = <Map<String, dynamic>>[];
  bool down = false;
  int? refuse;

  /// How many documents this patient has, newest first.
  int documents = 0;
  final pages = <String>[];

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final path = options.path;
    if (down) {
      return handler.reject(DioException(
          requestOptions: options, type: DioExceptionType.connectionError));
    }
    void answer(dynamic data, {Headers? headers}) => handler.resolve(Response(
        requestOptions: options,
        statusCode: 200,
        data: data,
        headers: headers));
    if (path.endsWith('/viewed')) {
      if (refuse != null) {
        return handler.reject(DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            response:
                Response(requestOptions: options, statusCode: refuse, data: {
              'success': false,
              'error': {'code': 'NOT_FOUND', 'message': 'Not found.'}
            })));
      }
      told.add({
        'path': path,
        ...Map<String, dynamic>.from(options.data as Map),
      });
      return answer({'success': true, 'data': <String, dynamic>{}});
    }
    if (path.endsWith('/patients/me/documents')) {
      final limit = int.parse('${options.queryParameters['limit'] ?? 50}');
      final offset = int.parse('${options.queryParameters['offset'] ?? 0}');
      pages.add('$offset+$limit');
      // One more file arrives after the first page was read.
      if (offset > 0) documents++;
      return answer({
        'success': true,
        'data': [
          for (var i = offset; i < documents && i < offset + limit; i++)
            {
              'kind': 'INTAKE',
              'id': 'doc-${documents - i}',
              'appointment_id': 'apt-1',
              'created_at': '2027-01-01T08:00:00Z',
            }
        ]
      });
    }
    if (path.contains('/documents/download')) {
      return answer(Uint8List.fromList([1, 2, 3]),
          headers: Headers.fromMap({
            'content-type': ['image/jpeg']
          }));
    }
    asked.add('$path ${options.queryParameters}');
    answer({
      'success': true,
      'data': {'download_url': '/api/v1/documents/download?token=abc'}
    });
  }
}

void main() {
  late Directory dir;
  late _MemoryStore secure;
  late _Server server;
  late PatientCacheStore cache;

  final document = PatientDocumentDto.fromJson(const {
    'kind': 'PRESCRIPTION',
    'id': '0d2c6b1e-0000-4000-8000-000000000001',
    'appointment_id': 'apt-1',
    'rx_number': 'RX-1',
    'page_number': 1,
    'mime_type': 'image/jpeg',
    'created_at': '2027-01-01T08:00:00Z',
  });

  VaultRepository repository() {
    final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/v1'));
    dio.interceptors.add(server);
    return VaultRepository(ApiClient(dio: dio, tokenStore: secure),
        cache: cache,
        offline: OfflineDocumentStore(secure, directory: () async => dir));
  }

  Future<void> settle() => Future.delayed(const Duration(milliseconds: 50));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('viewed-');
    secure = _MemoryStore();
    server = _Server();
    cache = PatientCacheStore(secure);
    await cache.initializeScope('patient-1');
  });
  tearDown(() => dir.delete(recursive: true));

  // EC-28 (edge cases 2027-01-01): the list alone recorded every prescription
  // as seen by the patient, and a real opening later was never recorded.
  test('saving for offline is not viewing, opening the copy is', () async {
    final repo = repository();
    expect(await repo.saveForOffline([document]), {document.id});
    expect(server.asked.single, contains('offline_copy: true'));
    expect(server.told, isEmpty);

    await repo.fetchDocumentBytes(document.appointmentId, document.id);
    await settle();
    expect(server.asked, hasLength(1), reason: 'not downloaded again');
    expect(server.told.single['path'],
        endsWith('/appointments/apt-1/documents/${document.id}/viewed'));
    expect(DateTime.parse(server.told.single['opened_at'] as String).isUtc,
        isTrue);
  });

  test('a document that is opened at once is an ordinary download', () async {
    final repo = repository();
    await repo.fetchDocumentBytes(document.appointmentId, document.id);
    await settle();
    expect(server.asked.single, isNot(contains('offline_copy')));
    expect(server.told, isEmpty, reason: 'the download itself says it');
  });

  test('an opening without a connection is told later, once', () async {
    await repository().saveForOffline([document]);
    server.down = true;
    final before = DateTime.now().toUtc();
    await repository().fetchDocumentBytes(document.appointmentId, document.id);
    await settle();
    expect(server.told, isEmpty);

    // The app is closed and opened again, now with a connection.
    server.down = false;
    final later = repository();
    await later.fetchDocumentBytes(document.appointmentId, document.id);
    await settle();
    expect(server.told, hasLength(2));
    final first = DateTime.parse(server.told.first['opened_at'] as String);
    expect(first.difference(before).inSeconds.abs(), lessThan(5));
    await later.fetchDocumentBytes(document.appointmentId, document.id);
    await settle();
    expect(server.told, hasLength(3), reason: 'nothing is told twice');
  });

  // EC-29: the list ended after 50 files, without a word.
  test('a long-time patient sees every file, each once', () async {
    server.documents = 230;
    final all = await repository().documents();
    expect(server.pages, ['0+100', '100+100', '200+100']);
    expect(all.map((d) => d.id).toSet(), hasLength(all.length));
    expect(all.map((d) => d.id), containsAll(['doc-230', 'doc-51', 'doc-1']));
    expect((await repository().cachedDocuments()), hasLength(all.length),
        reason: 'offline shows them too');
  });

  test('most patients need one request', () async {
    server.documents = 12;
    expect(await repository().documents(), hasLength(12));
    expect(server.pages, hasLength(1));
  });

  test('a server that does not know this yet is not asked for ever', () async {
    await repository().saveForOffline([document]);
    server.refuse = 404;
    await repository().fetchDocumentBytes(document.appointmentId, document.id);
    await settle();
    expect((await cache.read('documents_opened'))?.data, isEmpty);
  });
}
