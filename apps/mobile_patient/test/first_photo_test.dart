// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/cache/encrypted_file_store.dart';
import 'package:hellodoctor_mobile_patient/core/cache/saved_photos.dart';
import 'package:hellodoctor_mobile_patient/core/media/first_photo.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/photo_review.dart';
import 'package:hellodoctor_mobile_patient/features/auth/first_photo_step.dart';

class _Tokens implements TokenStore {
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

/// The profile picture chosen in the first step of signing up (product owner,
/// 2027-01-02): it waits on the phone and reaches only the account made with
/// the same email address.
void main() {
  const key = '/own/photo';
  final photo =
      ReviewedPhoto(Uint8List.fromList(List.filled(300, 7)), 'image/jpeg');
  late Directory folder;
  late _Tokens tokens;
  late DateTime now;
  late List<int> sent;
  Uint8List? onServer;
  Object? answer;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('first_photo');
    tokens = _Tokens();
    now = DateTime(2027, 1, 2, 9);
    sent = [];
    onServer = null;
    answer = null;
    SavedPhotos.clear();
  });
  tearDown(() async {
    if (folder.existsSync()) await folder.delete(recursive: true);
  });

  /// The app as it starts: everything is read from the phone again.
  FirstPhoto start() => FirstPhoto.on(
      EncryptedFileStore(tokens,
          folder: 'first_photo',
          keyName: 'first_photo_key_v1',
          maxTotalBytes: 4 << 20,
          directory: () async => folder),
      now: () => now);

  Future<bool> send(FirstPhoto first) => first.send(key,
      existing: () async => onServer,
      upload: (bytes, mimeType) async {
        sent.add(bytes.length);
        if (answer != null) throw answer!;
      });

  Future<FirstPhoto> signedUp([String address = 'Amina@Example.test ']) async {
    final first = start();
    await first.keep(photo);
    await first.belongsTo(address);
    return first;
  }

  test('goes once to the account with the same address', () async {
    final first = await signedUp();
    expect(await send(first), isFalse, reason: 'nobody is signed in');
    expect(sent, isEmpty);

    // The app was closed on the code screen.
    final again = start();
    await again.signedIn('amina@example.test');
    expect(await send(again), isTrue);
    expect(sent, [300]);
    expect(SavedPhotos.peek(key), photo.bytes,
        reason: 'pages show it without asking');
    expect(await send(again), isFalse);
    expect(await start().chosen(), isNull);
    expect(sent, hasLength(1));
  });

  test('somebody else signing in deletes it', () async {
    final first = await signedUp();
    await first.signedIn('brian@example.test');
    expect(await send(first), isFalse);
    await first.signedIn('amina@example.test');
    expect(await send(first), isFalse);
    expect(sent, isEmpty);
  });

  test('a photo never sent with a sign-up reaches nobody', () async {
    final first = start();
    await first.keep(photo);
    await first.signedIn('amina@example.test');
    expect(await send(first), isFalse);
    expect(sent, isEmpty);
    expect(await first.chosen(), isNull);
  });

  test('a picture the account already has stays', () async {
    final first = await signedUp();
    await first.signedIn('amina@example.test');
    onServer = Uint8List.fromList([1, 2, 3]);
    expect(await send(first), isFalse);
    expect(sent, isEmpty);
    onServer = null;
    SavedPhotos.clear();
    expect(await send(start()), isFalse, reason: 'it was deleted');
  });

  test('without an answer the next start sends it; a refusal ends it',
      () async {
    final first = await signedUp();
    await first.signedIn('amina@example.test');
    for (final lost in [
      const ApiException(null, 'no connection'),
      const ApiException(503, 'busy'),
      const ApiException(429, 'slow down'),
    ]) {
      answer = lost;
      expect(await send(start()), isFalse);
    }
    expect(sent, hasLength(3));
    answer = null;
    expect(await send(start()), isTrue);
    expect(sent, hasLength(4));

    final second = await signedUp();
    SavedPhotos.clear();
    await second.signedIn('amina@example.test');
    answer = const ApiException(422, 'not a photo');
    expect(await send(second), isFalse);
    answer = null;
    expect(await send(start()), isFalse);
    expect(sent, hasLength(5));
  });

  test('leaving the sign-up deletes it, unless it was sent', () async {
    final first = start();
    await first.keep(photo);
    expect((await start().chosen())?.bytes, photo.bytes,
        reason: 'Android closed the app meanwhile');
    await first.left();
    expect(await first.chosen(), isNull);

    final second = await signedUp();
    await second.left();
    await second.signedIn('amina@example.test');
    expect(await send(second), isTrue);
  });

  test('too old: deleted', () async {
    final first = start();
    await first.keep(photo);
    now = now.add(const Duration(minutes: 31));
    expect(await first.chosen(), isNull);

    final second = await signedUp();
    now = now.add(const Duration(days: 31));
    await second.signedIn('amina@example.test');
    expect(await send(second), isFalse);
    expect(sent, isEmpty);
  });

  test('nothing readable lies on the phone', () async {
    await signedUp();
    final files = folder.listSync(recursive: true).whereType<File>();
    expect(files, isNotEmpty);
    for (final f in files) {
      final bytes = await f.readAsBytes();
      expect(String.fromCharCodes(bytes), isNot(contains('example.test')));
      expect(String.fromCharCodes(bytes),
          isNot(contains(String.fromCharCodes(List.filled(16, 7)))));
    }
  });

  testWidgets('the step: add one, change it, or do it later', (tester) async {
    tester.view.physicalSize = const Size(411, 923);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://localhost/api/v1')),
        tokenStore: tokens);
    addTearDown(api.dispose);
    ReviewedPhoto? chosen;
    var next = 0;
    late StateSetter set;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: StatefulBuilder(builder: (context, setState) {
      set = setState;
      return FirstPhotoStep(
          api: api,
          photo: chosen,
          onPhoto: (value) => setState(() => chosen = value),
          onNext: () => next++);
    }))));
    await tester.pumpAndSettle();
    expect(find.text('Add photo'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);
    await tester.tap(find.text('Skip, do it later'));
    expect(next, 1);

    await tester.tap(find.text('Add photo'));
    await tester.pumpAndSettle();
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Choose Photo'), findsOneWidget);
    expect(find.text('Remove photo'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    set(() => chosen = ReviewedPhoto(_png, 'image/png'));
    await tester.pumpAndSettle();
    expect(find.text('Skip, do it later'), findsNothing);
    await tester.tap(find.text('Continue'));
    expect(next, 2);
    await tester.tap(find.text('Change photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove photo'));
    await tester.pumpAndSettle();
    expect(chosen, isNull);
    expect(find.text('Add photo'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// One transparent pixel.
final _png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, //
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, //
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x62, 0x00, 0x01, 0x00, 0x00, //
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, //
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);
