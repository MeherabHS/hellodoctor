import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/device/frost_guard.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';
import 'package:hellodoctor_mobile/core/widgets/unread_badge.dart';

/// The bottom bar's blur is for phones that paint it in time (measured
/// 2026-12-26: with weak graphics it took every frame from 25 to 64 ms).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    FrostGuard.reset();
  });
  tearDown(FrostGuard.reset);

  void paint(int frames, int ms) {
    for (var i = 0; i < frames; i++) {
      FrostGuard.painted(Duration(milliseconds: ms));
    }
  }

  Future<String?> saved() =>
      const FlutterSecureStorage().read(key: FrostGuard.storageKey);

  test('a phone that keeps missing 60 a second gets plain glass', () async {
    paint(23, 30);
    expect(FrostGuard.inTime.value, isTrue);
    paint(1, 30);
    expect(FrostGuard.inTime.value, isFalse);
    await pumpEventQueue();
    expect(
        DateTime.parse((await saved())!).difference(DateTime.now()).inMinutes,
        0);
  });

  test('very weak graphics are noticed within the first moments', () async {
    // The frames of the app's opening picture come before the bar's.
    for (final ms in [53, 235, 9, 148, 28, 28]) {
      paint(1, ms);
    }
    paint(11, 57);
    expect(FrostGuard.inTime.value, isTrue);
    paint(1, 57);
    expect(FrostGuard.inTime.value, isFalse);
    await pumpEventQueue();
    expect(await saved(), isNotNull);
  });

  test('a good phone may open heavily', () {
    // Drawing everything for the first time, then a page that is not ready.
    paint(1, 400);
    paint(10, 60);
    paint(5, 12);
    paint(11, 90);
    paint(600, 8);
    expect(FrostGuard.inTime.value, isTrue);
  });

  test('a good phone keeps its frost through heavy moments', () async {
    // Waiting for the screen is not being late, and opening a page is heavy.
    paint(100, 16);
    paint(15, 40);
    paint(200, 16);
    paint(20, 90);
    paint(400, 5);
    expect(FrostGuard.inTime.value, isTrue);
    // Found fine: nothing is timed any more.
    paint(60, 90);
    expect(FrostGuard.inTime.value, isTrue);
    expect(await saved(), isNull);
  });

  test('a slow phone is remembered for a week, then timed again', () async {
    String ago(int days) =>
        DateTime.now().subtract(Duration(days: days)).toIso8601String();
    for (final (value, frosted) in [
      (ago(1), false),
      (ago(6), false),
      (ago(8), true),
      ('nonsense', true)
    ]) {
      FrostGuard.reset();
      FlutterSecureStorage.setMockInitialValues({FrostGuard.storageKey: value});
      await FrostGuard.load();
      expect(FrostGuard.inTime.value, frosted, reason: value);
    }
  });

  testWidgets('the bar changes to plain glass and keeps its tab and number',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: DoctorTokens.doctorTheme(),
        home: Scaffold(
            bottomNavigationBar:
                DoctorBottomNav(selected: 1, unread: 3, onSelected: (_) {}))));
    await tester.pumpAndSettle();
    BackdropFilter frost() => tester.widget(find.byType(BackdropFilter));
    double glass() => (tester
            .widget<Container>(find
                .descendant(
                    of: find.byType(BackdropFilter),
                    matching: find.byType(Container))
                .first)
            .decoration! as BoxDecoration)
        .gradient!
        .colors
        .last
        .a;
    final clear = glass();
    expect(frost().enabled, isTrue);
    paint(30, 60);
    await tester.pump();
    expect(frost().enabled, isFalse);
    expect(glass(), greaterThan(clear),
        reason: 'the page must not show through');
    expect(tester.hasRunningAnimations, isFalse);
    expect(find.text('Appointments'), findsOneWidget);
    expect(
        tester
            .widgetList<UnreadBadge>(find.byType(UnreadBadge))
            .map((b) => b.count),
        contains(3));
  });

  testWidgets('the dot on Home pulses at the first opening only',
      (tester) async {
    Widget home(Color color, Key key) =>
        MaterialApp(home: PulseDot(key: key, color: color, once: true));
    await tester.pumpWidget(home(Colors.green, const Key('1')));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
    await tester.pumpWidget(home(Colors.green, const Key('2')));
    expect(tester.hasRunningAnimations, isFalse);
    // Going on break is news, so it pulses again.
    await tester.pumpWidget(home(Colors.orange, const Key('2')));
    await tester.pump();
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
  });
}
