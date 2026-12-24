// Bug audit Care L9 (2026-12-22): ten minutes after the photo was loaded,
// "Remove photo" vanished from the photo sheet although the photo was still
// there (the cache had expired).
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/cache/saved_photos.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/widgets/person_photo.dart';
import 'package:hellodoctor_mobile/features/peer/peer_profile_photo.dart';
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

final _png = Uint8List.fromList(base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY'
    '42YAAAAASUVORK5CYII='));

void main() {
  tearDown(() {
    SavedPhotos.now = DateTime.now;
    SavedPhotos.clear();
  });

  testWidgets('Remove photo is still offered after the cache expires',
      (tester) async {
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(
        onRequest: (r, h) => h.reject(DioException(requestOptions: r))));
    final repo =
        PeerRepository(ApiClient(dio: dio, tokenStore: _MemoryStore()));
    PersonPhotoCache.put(ownPeerPhotoPath, _png);
    final later = DateTime.now().add(const Duration(days: 2));
    SavedPhotos.now = () => later;

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: PeerProfilePhotoPicker(
                    repo: repo, size: 80, fallback: const Text('NK'))))));
    await tester.pump();
    await tester.tap(find.byType(PeerProfilePhotoPicker));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('peer-photo-remove')), findsOneWidget);
  });
}
