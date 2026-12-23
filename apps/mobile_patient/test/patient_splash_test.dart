// The start-up splash. With THEME_SHOTS=<folder> it also saves a screenshot
// with the real fonts.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/kenyan_ring.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/patient_splash.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

final _out = Platform.environment['THEME_SHOTS'];

void main() {
  setUpAll(() async {
    if (_out == null) return;
    final text = FontLoader('Plus Jakarta Sans')
      ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf'));
    await text.load();
  });

  testWidgets('splash: ring, logo and restoring message', (tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MaterialApp(
            theme: PatientTokens.theme(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const PatientSplash())));
    await tester.pump(const Duration(milliseconds: 300));

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, PatientTokens.frostPage);
    final ring = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((p) => p.painter)
        .whereType<KenyanRingPainter>()
        // The splash's own ring (the frosted page behind every screen has
        // its corner rings too, covered here by the splash's solid page).
        .where((p) => p.color == PatientTokens.ringStrong)
        .single;
    expect(ring.color, PatientTokens.ringStrong);
    expect(find.text('AfyaMkononi'), findsOneWidget);
    final l10n =
        AppLocalizations.of(tester.element(find.byType(PatientSplash)));
    expect(find.text(l10n.restoringSession), findsOneWidget);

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
      File('$_out/patient-splash-light.png').writeAsBytesSync(bytes!);
    }
  });

  // B19 (bug audit 2026-12-22): overflowed on a landscape phone with large text.
  testWidgets('splash fits a landscape phone with doubled text',
      (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!),
        home: const PatientSplash()));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(find.text('AfyaMkononi'), findsOneWidget);
  });
}
