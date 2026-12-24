import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/patient_widgets.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/refresh_line.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

void main() {
  testWidgets('a refresh never moves the page, and shows only when it is slow',
      (tester) async {
    Future<double> page({required bool refreshing}) async {
      await tester.pumpWidget(MaterialApp(
          home: Column(children: [
        RefreshLine(refreshing: refreshing),
        const Text('page')
      ])));
      return tester.getTopLeft(find.text('page')).dy;
    }

    final line = find.byType(LinearProgressIndicator);
    final still = await page(refreshing: false);
    expect(await page(refreshing: true), still);
    await tester.pump(const Duration(milliseconds: 900));
    expect(line, findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    expect(line, findsOneWidget);
    expect(tester.getTopLeft(find.text('page')).dy, still);
    expect(await page(refreshing: false), still);
    expect(line, findsNothing);
    // Refreshed quickly: nothing was ever shown.
    await page(refreshing: true);
    await tester.pump(const Duration(milliseconds: 400));
    await page(refreshing: false);
    await tester.pump(const Duration(seconds: 2));
    expect(line, findsNothing);
  });

  testWidgets('the time of the last update never moves the page',
      (tester) async {
    Future<double> page({required bool refreshing, DateTime? at}) async {
      await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Material(
              child: Column(children: [
            CacheStatusBar(
                offline: false, refreshing: refreshing, lastUpdated: at),
            const Text('page')
          ]))));
      await tester.pump();
      return tester.getTopLeft(find.text('page')).dy;
    }

    final opening = await page(refreshing: true);
    expect(find.textContaining('Last updated'), findsNothing);
    expect(await page(refreshing: false, at: DateTime.now()), opening);
    expect(find.textContaining('Last updated'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
