import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/core/cache/doctor_cache_store.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';

class MemoryStore implements TokenStore {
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

void main() {
  String jwtFor(String subject) =>
      'e30.${base64UrlEncode(utf8.encode(jsonEncode({'sub': subject})))}.sig';

  test('earnings data cached by older builds is deleted and never written',
      () async {
    final store = MemoryStore();
    final cache = DoctorCacheStore(store);
    await cache.initializeScope(jwtFor('doctor-a'));
    // What a build from before the payment removal left on the phone.
    store.values['doctor_cache_v1_wallet'] = '{"data":{"total_gross":"800"}}';
    store.values['doctor_cache_v1_ledger'] = '{"data":[]}';
    store.values['doctor_cache_v1_payout_method'] = '{"data":{}}';
    store.values['doctor_cache_v1_statement_2026-09'] = '{"data":{}}';
    store.values['doctor_statement_cache_keys_v1'] =
        jsonEncode(['statement_2026-09']);
    await cache.write('wallet', {'total_gross': '900'});
    await cache.write('statement_2026-10', {'payable': '80'});
    expect(await store.read('doctor_cache_v1_statement_2026-10'), isNull);
    expect(await cache.read('wallet'), isNull);
    await cache.clear();
    for (final key in [
      'doctor_cache_v1_wallet',
      'doctor_cache_v1_ledger',
      'doctor_cache_v1_payout_method',
      'doctor_cache_v1_statement_2026-09',
      'doctor_statement_cache_keys_v1',
    ]) {
      expect(store.values.containsKey(key), isFalse, reason: key);
    }
  });

  test('cache is scoped, versioned and records freshness metadata', () async {
    final store = MemoryStore();
    final cache = DoctorCacheStore(store);
    await cache.initializeScope('doctor-a-refresh');
    await cache.write(
        'queue',
        [
          {'id': 'a1'}
        ],
        ttl: const Duration(minutes: 5));
    final saved = await cache.read('queue');
    expect(saved?.data, isA<List>());
    expect(saved?.scope, isNotEmpty);
    expect(saved?.cachedAt, isNotNull);
    expect(saved?.isExpired, isFalse);
    await cache.clear();
    expect(await cache.read('queue'), isNull);
    expect(await store.read('doctor_cache_scope_v1'), isNull);
  });

  test('corrupt and incompatible cache entries are discarded safely', () async {
    final store = MemoryStore();
    final cache = DoctorCacheStore(store);
    await cache.initializeScope('doctor-a');
    await store.write('doctor_cache_v1_queue', '{bad json');
    expect(await cache.read('queue'), isNull);
    await store.write('doctor_cache_v1_queue',
        '{"schema_version":999,"scope":"x","cached_at":"2026-01-01T00:00:00Z","data":[]}');
    expect(await cache.read('queue'), isNull);
  });

  test('expired entries remain readable as stale data and expose expiry',
      () async {
    final store = MemoryStore();
    final cache = DoctorCacheStore(store);
    await cache.initializeScope('doctor-a');
    await cache.write('queue', [], ttl: const Duration(seconds: -1));
    expect((await cache.read('queue'))?.isExpired, isTrue);
  });

  test('a different authenticated scope cannot read prior doctor data',
      () async {
    final store = MemoryStore();
    final first = DoctorCacheStore(store);
    await first.initializeScope(jwtFor('doctor-a'));
    await first.write('wallet', {'final_net': '80'});
    final second = DoctorCacheStore(store);
    await second.initializeScope(jwtFor('doctor-b'));
    expect(await second.read('wallet'), isNull);
  });

  // Bug audit Care L14 (2026-12-22): the snapshot's "last updated" was the
  // newest saved part, so a just-saved profile made an old queue look
  // current. It is the oldest part shown.
  test('the saved snapshot reports its oldest part', () async {
    final store = MemoryStore();
    final cache = DoctorCacheStore(store);
    await cache.initializeScope('doctor-a');
    await cache.write('queue', [], ttl: const Duration(minutes: 5));
    final queueSavedAt = (await cache.read('queue'))!.cachedAt;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await cache.write('profile', {'full_name': 'Dr. Test'},
        ttl: const Duration(hours: 12));
    final repo = DoctorRepository(ApiClient(dio: Dio()), cache: cache);
    final snapshot = await repo.cachedSnapshot();
    expect(snapshot.lastUpdatedAt, queueSavedAt);
  });
}
