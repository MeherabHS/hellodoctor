// The start-up splash in both themes. With THEME_SHOTS=<folder> it also
// saves light and dark screenshots with the real fonts.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/theme/care_glass.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/care_splash.dart';
import 'package:hellodoctor_mobile/core/widgets/kenyan_ring.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

final _out = Platform.environment['THEME_SHOTS'];

void main() {
  setUpAll(() async {
    if (_out == null) return;
    final text = FontLoader('Plus Jakarta Sans')
      ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf'));
    await text.load();
  });

  for (final dark in [false, true]) {
    testWidgets(
        'splash: ring, logo and restoring message (${dark ? 'dark' : 'light'})',
        (tester) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
          key: key,
          child: MaterialApp(
              theme: DoctorTokens.theme(),
              darkTheme: DoctorTokens.darkTheme(),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              home: const CareSplash())));
      await tester.pump(const Duration(milliseconds: 300));

      final glass = dark ? CareGlass.dark : CareGlass.light;
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, glass.page);
      final ring = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((p) => p.painter)
          .whereType<KenyanRingPainter>()
          .single;
      expect(ring.color, glass.ringStrong);
      expect(find.text('AfyaMkononi'), findsOneWidget);
      expect(find.text('Care'), findsOneWidget);
      expect(find.text('Restoring your secure session…'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget, reason: 'the logo, once');

      if (_out != null) {
        for (final e in find.byType(Image).evaluate().toList()) {
          await tester
              .runAsync(() => precacheImage((e.widget as Image).image, e));
        }
        await tester.pump(const Duration(milliseconds: 100));
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final bytes = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          return data!.buffer.asUint8List();
        });
        Directory(_out!).createSync(recursive: true);
        File('$_out/care-splash-${dark ? 'dark' : 'light'}.png')
            .writeAsBytesSync(bytes!);
      }
    });
  }

  // Bug audit Care L13 (2026-12-22): the splash line was English only.
  testWidgets('the splash reads in Kiswahili', (tester) async {
    await tester.pumpWidget(MaterialApp(
        locale: const Locale('sw'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: DoctorTokens.theme(),
        home: const CareSplash()));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Inarejesha kipindi chako salama…'), findsOneWidget);
  });
}
