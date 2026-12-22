// Bug audit F27 (2026-12-22): a doctor's photo that arrived after the avatar
// had switched to another doctor was shown, and cached, as the other
// doctor's photo.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/directory_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/doctor_photo_avatar.dart';

class _NoopStore implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

class _Repo extends DirectoryRepository {
  _Repo() : super(ApiClient(dio: Dio(), tokenStore: _NoopStore()));
  final slowA = Completer<Uint8List?>();
  // A real 1x1 PNG each, told apart by a byte after the image's end marker
  // (decoders ignore it).
  final photoA = Uint8List.fromList([..._png, 1]);
  final photoB = Uint8List.fromList([..._png, 2]);
  @override
  Future<Uint8List?> fetchDoctorPhotoBytes(String doctorId) =>
      doctorId == 'doctor-a' ? slowA.future : Future.value(photoB);
}

void main() {
  testWidgets('a late photo for the previous doctor is not shown or cached',
      (tester) async {
    final repo = _Repo();
    Widget avatar(String id) => MaterialApp(
        home: DoctorPhotoAvatar(
            doctorId: id,
            initials: 'DR',
            hasPhoto: true,
            photoUpdatedAt: DateTime.utc(2026, 12, 1),
            repo: repo));
    Uint8List? shown() {
      final image = tester
          .widget<CircleAvatar>(find.byType(CircleAvatar))
          .backgroundImage;
      return image is MemoryImage ? image.bytes : null;
    }

    await tester.pumpWidget(avatar('doctor-a'));
    await tester.pumpWidget(avatar('doctor-b'));
    await tester.pump();
    expect(shown(), repo.photoB);

    repo.slowA.complete(repo.photoA); // doctor A's photo arrives late
    await tester.pump();
    expect(shown(), repo.photoB, reason: 'still doctor B');

    // A fresh doctor-B avatar reads the cache: it must hold B's photo.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(avatar('doctor-b'));
    await tester.pump();
    expect(shown(), repo.photoB);
  });
}

final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY'
    '42YAAAAASUVORK5CYII=');
