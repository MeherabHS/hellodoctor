import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/device/picture_memory.dart';
import 'package:image/image.dart' as img;

/// A photo as the server may store it: 2,000 pixels wide.
final Uint8List _photo =
    img.encodeJpg(img.Image(width: 2000, height: 1000), quality: 50);

void main() {
  final pictures = TestWidgetsFlutterBinding.ensureInitialized().imageCache;
  setUp(pictures.clear);
  tearDown(() => PictureMemory.limit(weak: false));

  Future<void> show(WidgetTester tester, List<ImageProvider> photos) async {
    await tester.pumpWidget(MaterialApp(
        home: Wrap(children: [
      for (final photo in photos)
        Image(image: photo, width: 48, height: 48, fit: BoxFit.cover)
    ])));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
  }

  test('weak phones keep fewer pictures, and a call gets the room', () {
    PictureMemory.limit(weak: false);
    expect(pictures.maximumSizeBytes, 48 * 1024 * 1024);
    PictureMemory.startCall();
    expect(pictures.maximumSizeBytes, 32 * 1024 * 1024);
    PictureMemory.endCall();
    expect(pictures.maximumSizeBytes, 48 * 1024 * 1024);

    PictureMemory.limit(weak: true);
    PictureMemory.startCall();
    expect(pictures.maximumSizeBytes, 24 * 1024 * 1024);
    PictureMemory.endCall();
    expect(pictures.maximumSizeBytes, 24 * 1024 * 1024);
  });

  testWidgets('a large profile photo is opened at the size it is shown',
      (tester) async {
    await show(tester, [MemoryImage(_photo)]);
    expect(pictures.currentSizeBytes, greaterThan(7 * 1024 * 1024));
    pictures.clear();
    await tester.pumpWidget(const SizedBox.shrink());

    await show(tester, [SmallPhoto(_photo, size: 48, density: 3)]);
    // 288 by 144 pixels: the cut-out circle still has one for every dot.
    expect(pictures.currentSizeBytes, greaterThan(0));
    expect(pictures.currentSizeBytes, lessThan(300 * 1024));
  });

  testWidgets('a small photo is never blown up', (tester) async {
    final small = img.encodePng(img.Image(width: 20, height: 10));
    await show(tester, [SmallPhoto(small, size: 48, density: 3)]);
    expect(pictures.currentSizeBytes, lessThan(2 * 1024));
  });

  test('the same photo at another size is another picture', () {
    final one = SmallPhoto(_photo, size: 48, density: 3);
    expect(one, SmallPhoto(_photo, size: 48, density: 3));
    expect(one, isNot(SmallPhoto(_photo, size: 96, density: 3)));
    expect(one.hashCode, SmallPhoto(_photo, size: 48, density: 3).hashCode);
  });

  testWidgets('a page whose file is gone shows the plain tile', (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Image(
            image: ResizeImage(FileImage(File('no such file.jpg')),
                width: 400, height: 400, policy: ResizeImagePolicy.fit),
            errorBuilder: (_, __, ___) => const Text('plain tile'))));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    expect(find.text('plain tile'), findsOneWidget);
  });
}
