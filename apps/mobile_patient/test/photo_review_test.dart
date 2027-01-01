// Product owner (2026-12-23): a photo can come out sideways, and the person
// must be able to turn it before it is sent.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/photo_review.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:image/image.dart' as img;

Uint8List _photo(int width, int height) =>
    img.encodeJpg(img.Image(width: width, height: height));

/// Opens the review for [bytes]; [result] holds what it returned once closed.
Future<List<ReviewedPhoto?>> _open(WidgetTester tester, Uint8List bytes) async {
  final result = <ReviewedPhoto?>[];
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () async => result.add(await reviewPhoto(context, bytes)),
        child: const Text('open'),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  test('turning a photo once makes a wide photo tall', () async {
    final turned = await turnPhoto(_photo(4, 2), 1);
    final decoded = img.decodeJpg(turned)!;
    expect((decoded.width, decoded.height), (2, 4));
  });

  // Product owner (2026-12-28): more than the server keeps is not sent, so a
  // photo also arrives from a slow phone.
  test('a heavy photo is made small enough and stays the right way up',
      () async {
    // Noise, the hardest thing to compress.
    final noise = img.Image(width: 2600, height: 1300);
    var seed = 7;
    for (final pixel in noise) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      pixel.setRgb(seed >> 7 & 255, seed >> 11 & 255, seed >> 15 & 255);
    }
    final heavy = img.encodeJpg(noise, quality: 95);
    expect(heavy.length, greaterThan(kPhotoSendBytes));
    final sent = await photoToSend(heavy);
    final decoded = img.decodeJpg(sent.bytes)!;
    expect((decoded.width, decoded.height), (2000, 1000));
    expect(sent.bytes.length, lessThan(heavy.length ~/ 2));

    // A page with lines of writing fits, and a screenshot becomes a JPEG.
    final page = img.Image(width: 2400, height: 3200);
    for (final pixel in page) {
      final ink = pixel.y % 90 < 30 && pixel.x % 31 < 4;
      pixel.setRgb(ink ? 20 : 250 - pixel.x % 5, ink ? 20 : 248, 245);
    }
    final shot = img.encodePng(page, level: 0);
    expect(shot.length, greaterThan(kPhotoSendBytes));
    final paper = await photoToSend(shot);
    expect(paper.mimeType, 'image/jpeg');
    expect(paper.bytes.length, lessThanOrEqualTo(kPhotoSendBytes));
  });

  test('a small photo, or one this phone cannot read, is not touched',
      () async {
    final small = _photo(4, 2);
    expect((await photoToSend(small)).bytes, same(small));
    final unreadable = Uint8List(kPhotoSendBytes + 1)
      ..setAll(0, const [0xFF, 0xD8, 0xFF]);
    expect((await photoToSend(unreadable)).bytes, same(unreadable));
  });

  // EC-27 and EC-43 (edge cases 2027-01-01): a screenshot was sent as a PNG
  // because of its name, although the picker had made it a JPEG, and the
  // server refused it every time.
  test('the type comes from the picture, never from its name', () async {
    expect((await photoToSend(_photo(4, 2))).mimeType, 'image/jpeg');
    final png = img.encodePng(img.Image(width: 4, height: 2));
    expect((await photoToSend(png)).mimeType, 'image/png');
    // Any other picture is made into a JPEG.
    final gif = img.encodeGif(img.Image(width: 4, height: 2));
    final sent = await photoToSend(gif);
    expect(sent.mimeType, 'image/jpeg');
    expect(photoType(sent.bytes), 'image/jpeg');
    // What is no picture is said at once, not after the upload.
    await expectLater(photoToSend(Uint8List.fromList(List.filled(64, 65))),
        throwsA(anything));
  });

  testWidgets('a file that is no picture says so and sends nothing',
      (tester) async {
    final result = await _open(tester, Uint8List.fromList(List.filled(64, 65)));
    await tester.runAsync(() async {
      await tester.tap(find.text('Use photo'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();
    expect(find.textContaining('could not be used'), findsOneWidget);
    expect(result, isEmpty);
  });

  testWidgets('Rotate turns the preview a quarter at a time', (tester) async {
    await _open(tester, _photo(4, 2));
    expect(find.text('Check your photo'), findsOneWidget);
    int turns() =>
        tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns;
    expect(turns(), 0);
    await tester.tap(find.byKey(const ValueKey('photo-review-rotate')));
    await tester.pump();
    expect(turns(), 1);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('photo-review-rotate')));
      await tester.pump();
    }
    expect(turns(), 0, reason: 'four turns are a full circle');
  });

  testWidgets('an untouched photo is sent exactly as picked', (tester) async {
    final bytes = _photo(4, 2);
    final result = await _open(tester, bytes);
    await tester.tap(find.byKey(const ValueKey('photo-review-use')));
    await tester.pumpAndSettle();
    expect(result.single!.bytes, same(bytes));
    expect(result.single!.mimeType, 'image/jpeg');
  });

  testWidgets('a turned photo is sent turned', (tester) async {
    final result = await _open(tester, _photo(4, 2));
    await tester.tap(find.byKey(const ValueKey('photo-review-rotate')));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('photo-review-use')));
      for (var i = 0; i < 50 && result.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    final decoded = img.decodeJpg(result.single!.bytes)!;
    expect((decoded.width, decoded.height), (2, 4));
    expect(result.single!.mimeType, 'image/jpeg');
  });

  // The clock and battery stayed white on the light page behind the review,
  // and the review's own title was dark on black (2026-12-24).
  testWidgets('title and phone icons are readable on and after the black page',
      (tester) async {
    Brightness? icons() => SystemChrome.latestStyle?.statusBarIconBrightness;
    await tester.pumpWidget(MaterialApp(
      theme: PatientTokens.theme(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('Ask a health question')),
          body: TextButton(
            onPressed: () => reviewPhoto(context, _photo(4, 2)),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(icons(), Brightness.dark);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(icons(), Brightness.light);
    final title = tester.renderObject<RenderParagraph>(find.descendant(
        of: find.text('Check your photo'), matching: find.byType(RichText)));
    expect(title.text.style!.color, Colors.white);

    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(icons(), Brightness.dark);
  });

  testWidgets('Cancel sends nothing', (tester) async {
    final result = await _open(tester, _photo(4, 2));
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(result.single, isNull);
  });
}
