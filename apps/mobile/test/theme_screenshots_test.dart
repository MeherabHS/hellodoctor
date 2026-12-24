// Renders the Care screens from the design-preview fixtures with the real
// fonts, for reviewing dark mode and for proving light mode is unchanged.
// Skipped unless asked:
//   THEME_SHOTS=<output folder> flutter test test/theme_screenshots_test.dart
//     [--dart-define=PREVIEW_ROLE=PEER] [--dart-define=PREVIEW_THEME=dark]
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/widgets/pill_bottom_nav.dart';
import 'package:hellodoctor_mobile/core/widgets/doctor_widgets.dart';
import 'package:hellodoctor_mobile/core/widgets/hold_to_confirm.dart';
import 'package:hellodoctor_mobile/dev/design_preview_main.dart' as preview;
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart'
    show CaseHistoryCard;
import 'package:hellodoctor_mobile/features/home/home_pages.dart'
    show AppointmentRow;

final _out = Platform.environment['THEME_SHOTS'];

/// Logical screen width (dp); 390 unless SHOT_WIDTH is set (e.g. 360).
final _width = double.tryParse(Platform.environment['SHOT_WIDTH'] ?? '') ?? 390;
const _role = String.fromEnvironment('PREVIEW_ROLE', defaultValue: 'DOCTOR');
const _theme = String.fromEnvironment('PREVIEW_THEME', defaultValue: 'light');
const _screen = String.fromEnvironment('PREVIEW_SCREEN');
const _slots = String.fromEnvironment('PREVIEW_SLOTS');
const _verification = String.fromEnvironment('PREVIEW_VERIFICATION');
const _peerMode = String.fromEnvironment('PREVIEW_PEER');
const _onboarding = bool.fromEnvironment('PREVIEW_ONBOARDING');

/// A fixture variant opens on one screen (or, for PREVIEW_PEER, the tabs).
final _tag = [
  _screen,
  _slots,
  _verification,
  _peerMode,
  if (_onboarding) 'ONBOARDING'
].where((t) => t.isNotEmpty).join('-').toLowerCase();

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  for (final element in find.byType(Image).evaluate().toList()) {
    final image = (element.widget as Image).image;
    await tester.runAsync(() => precacheImage(image, element));
  }
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _shot(WidgetTester tester, String name) async {
  await _settle(tester);
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final bytes = await tester.runAsync(() async {
    final image = await layer.toImage(Offset.zero & tester.view.physicalSize);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  const role = _role == 'PEER' ? 'peer' : 'doctor';
  final prefix = _tag.isEmpty ? role : '$role-$_tag';
  File('$_out/$prefix-$name-$_theme.png').writeAsBytesSync(bytes!);
}

/// Unmounts the preview and lets its pending requests and timers finish.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 2));
}

Future<void> _tab(WidgetTester tester, int index) async {
  final tabs = find.descendant(
      of: find.byType(PillBottomNav), matching: find.byType(Tooltip));
  await tester.tap(tabs.at(index));
}

Future<void> _back(WidgetTester tester) async {
  tester.state<NavigatorState>(find.byType(Navigator).first).maybePop();
  await _settle(tester);
}

Future<void> _openFromList(
    WidgetTester tester, String title, String name) async {
  final row = find.text(title);
  if (row.evaluate().isEmpty) return;
  await tester.ensureVisible(row.first);
  await tester.tap(row.first);
  await _shot(tester, name);
  await _back(tester);
}

void main() {
  setUpAll(() async {
    if (_out == null) return;
    Directory(_out!).createSync(recursive: true);
    final text = FontLoader('Plus Jakarta Sans')
      ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf'));
    await text.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('Care screens', (tester) async {
    tester.view.physicalSize = Size(_width * 2, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await preview.main();
    await _shot(tester, '0-home');
    if (_screen == 'CALL_ENDED') {
      await tester.tap(find.text('Patient Case History'));
      await _shot(tester, 'case-history');
      await _back(tester);
    }
    if (_screen == 'CALL') {
      await tester.tap(find.byIcon(Icons.call_end));
      await _settle(tester);
      final finger = await tester
          .startGesture(tester.getCenter(find.byType(HoldToConfirm)));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 620));
      final view = tester.binding.renderViews.first;
      final layer = view.debugLayer! as OffsetLayer;
      final bytes = await tester.runAsync(() async {
        final image =
            await layer.toImage(Offset.zero & tester.view.physicalSize);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        return data!.buffer.asUint8List();
      });
      File('$_out/hold-$_theme.png').writeAsBytesSync(bytes!);
      await finger.up();
    }
    if (_tag.isNotEmpty && _peerMode.isEmpty) return _finish(tester);
    if (_role == 'PEER') {
      const names = ['1-requests', '2-schedule', '3-chats', '4-profile'];
      for (var i = 0; i < names.length; i++) {
        await _tab(tester, i + 1);
        await _shot(tester, names[i]);
      }
      return _finish(tester);
    }
    await _tab(tester, 1);
    await _shot(tester, '1-appointments');
    await tester.tap(find.byType(AppointmentRow).at(1));
    await _shot(tester, '14-patient-details');
    await tester.tap(find.text('History').last);
    await _shot(tester, '15-patient-history');
    await tester.tap(find.byType(CaseHistoryCard).first);
    await _shot(tester, '17-past-visit');
    await _back(tester);
    await tester.tap(find.text('Files').last);
    await _shot(tester, '16-patient-files');
    await _back(tester);
    for (final name in ['Upcoming', 'Completed']) {
      await tester.tap(find.text(name).first);
      await _shot(tester, '1-appointments-${name.toLowerCase()}');
    }
    await _tab(tester, 2);
    await _shot(tester, '2-history');
    await _tab(tester, 3);
    await _shot(tester, '3-more');
    await _openFromList(tester, 'My Profile', '4-my-profile');
    await _openFromList(tester, 'Consultation Chats', '5-chats');
    await _openFromList(tester, 'Prescriptions', '6-prescriptions');
    await _openFromList(tester, 'My Articles', '7-articles');
    await _openFromList(
        tester, 'Notification Settings', '8-notification-settings');
    await _openFromList(tester, 'Security', '9-security');
    await _openFromList(tester, 'Legal, privacy & account', '10-legal');
    await _openFromList(
        tester, 'Answer HIV-related open questions from patients', '12-qna');
    final schedule = find.text('Availability & Schedule');
    // The rows above may have been scrolled out of the lazily built list.
    await tester.dragUntilVisible(
        schedule, find.byType(ListView).last, const Offset(0, 200));
    await _settle(tester);
    await tester.tap(schedule);
    await _shot(tester, '11-schedule');
    await _tab(tester, 0);
    await _settle(tester);
    await tester.tap(find.byType(NotificationBellAction).first);
    await _shot(tester, '13-notifications');
    await _finish(tester);
  }, skip: _out == null);
}
