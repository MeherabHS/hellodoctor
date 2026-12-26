import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/afya_auth_widgets.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/auth/doctor_registration_page.dart';
import 'package:hellodoctor_mobile/features/auth/welcome_pages.dart';

/// The two staff badges on the Welcome screen that choose who signs up.
void main() {
  Future<void> show(WidgetTester tester,
      {Size size = const Size(411, 914), double text = 1}) async {
    // The font of the app: the test font is far wider.
    await tester.runAsync(() => (FontLoader('Plus Jakarta Sans')
          ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
        .load());
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 26, bottom: 24);
    addTearDown(tester.view.reset);
    final auth = AuthCubit(ApiClient(
        dio: Dio()
          ..interceptors.add(InterceptorsWrapper(
              onRequest: (r, h) =>
                  h.reject(DioException(requestOptions: r))))));
    addTearDown(auth.close);
    await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        theme: DoctorTokens.theme(),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(text)),
            child: child!),
        home: WelcomePage(auth: auth)));
    await tester.pumpAndSettle();
  }

  final doctor = find.byKey(const ValueKey('join-doctor')),
      peer = find.byKey(const ValueKey('join-peer'));
  Finder within(Finder badge, Type type) =>
      find.descendant(of: badge, matching: find.byType(type));
  Rect photoOf(WidgetTester tester, Finder badge) =>
      tester.getRect(within(badge, ClipRRect));
  // The arrow is an Icon, whose letter is no RenderParagraph of a Text.
  List<RenderParagraph> wordsOf(WidgetTester tester, Finder badge) => [
        for (final text in within(badge, Text).evaluate())
          tester.renderObject<RenderParagraph>(find.descendant(
              of: find.byWidget(text.widget), matching: find.byType(RichText)))
      ];
  Rect rectOf(RenderBox box) => box.localToGlobal(Offset.zero) & box.size;

  for (final (name, badge, form) in [
    ('Doctor', doctor, RegistrationPage),
    ('Peer Navigator', peer, PeerRegistrationPage)
  ]) {
    testWidgets('$name opens its form, wherever the badge is touched',
        (tester) async {
      for (final (place, at) in <(String, Offset Function())>[
        ('photo', () => photoOf(tester, badge).center),
        ('role', () => rectOf(wordsOf(tester, badge).first).center),
        ('sentence', () => rectOf(wordsOf(tester, badge).last).center),
        ('arrow', () => tester.getCenter(within(badge, Icon))),
        ('band', () => tester.getRect(badge).topLeft + const Offset(24, 16)),
        (
          'corner',
          () => tester.getRect(badge).bottomRight - const Offset(12, 12)
        ),
      ]) {
        await show(tester);
        await tester.tapAt(at());
        await tester.pumpAndSettle();
        expect(find.byType(form), findsOneWidget, reason: place);
      }
    });
  }

  testWidgets('read out as two buttons, each with its sentence',
      (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester);
    for (final (badge, label) in [
      (
        doctor,
        'Register as Doctor. Provide clinical consultations, treatment and '
            'follow-up care.'
      ),
      (
        peer,
        'Register as Peer Navigator. Offer guidance, support and linkage to '
            'care services.'
      ),
    ]) {
      final node = tester.getSemantics(badge);
      expect(
          node,
          isSemantics(
              label: label,
              isButton: true,
              isFocusable: true,
              hasTapAction: true));
      expect(node.childrenCount, 0, reason: 'nothing else inside is read');
    }
    handle.dispose();
  });

  testWidgets('a keyboard or switch reaches both, Doctor first',
      (tester) async {
    for (final (tabs, form) in const [
      (1, RegistrationPage),
      (2, PeerRegistrationPage)
    ]) {
      await show(tester);
      for (var i = 0; i < tabs; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(form), findsOneWidget);
    }
  });

  for (final (size, text, pair) in const [
    (Size(320, 568), 1.0, false),
    (Size(320, 568), 2.0, false),
    (Size(360, 780), 1.0, true),
    (Size(360, 780), 2.0, false),
    (Size(411, 914), 1.0, true),
    (Size(411, 914), 1.3, false),
    (Size(480, 960), 1.0, true),
    (Size(800, 1280), 1.0, true),
    (Size(780, 360), 1.0, true),
  ]) {
    testWidgets(
        'at ${size.width}x${size.height}, text $text: '
        '${pair ? 'side by side' : 'one under the other'}, nothing cut off',
        (tester) async {
      await show(tester, size: size, text: text);
      expect(tester.takeException(), isNull);
      for (final badge in [doctor, peer]) {
        final box = tester.getRect(badge);
        final photo = photoOf(tester, badge);
        final arrow = tester.getRect(within(badge, Icon));
        expect(box.left, greaterThanOrEqualTo(0));
        expect(box.right, lessThanOrEqualTo(size.width));
        final words = wordsOf(tester, badge);
        expect(words, hasLength(2));
        for (final (part, edge) in [
          (arrow, box.deflate(4)),
          for (final part in [photo, ...words.map(rectOf)])
            (part, box.deflate(8)),
        ]) {
          expect(edge.expandToInclude(part), edge, reason: 'inside the badge');
        }
        expect(rectOf(words.first).overlaps(rectOf(words.last)), isFalse);
        for (final paragraph in words) {
          expect(rectOf(paragraph).overlaps(photo), isFalse);
          expect(rectOf(paragraph).overlaps(arrow), isFalse);
          expect(paragraph.didExceedMaxLines, isFalse);
          final all = paragraph.text.toPlainText();
          for (final word in RegExp(r'\S+').allMatches(all)) {
            final lines = paragraph
                .getBoxesForSelection(
                    TextSelection(
                        baseOffset: word.start, extentOffset: word.end),
                    boxHeightStyle: ui.BoxHeightStyle.max)
                .map((b) => b.top)
                .toSet();
            expect(lines, hasLength(1), reason: '"${word[0]}" stays whole');
          }
        }
      }
      final first = tester.getRect(doctor), second = tester.getRect(peer);
      if (pair) {
        expect(second.left - first.right, greaterThanOrEqualTo(14));
        expect((second.top, second.bottom), (first.top, first.bottom));
        expect(first.width, inInclusiveRange(150, 220));
        // Photos and sentences line up, however long the role is.
        expect(photoOf(tester, peer).top, photoOf(tester, doctor).top);
        expect(rectOf(wordsOf(tester, peer).last).top,
            rectOf(wordsOf(tester, doctor).last).top);
      } else {
        expect(second.top - first.bottom, greaterThanOrEqualTo(50),
            reason: 'room for the ribbon');
        expect((second.left, second.right), (first.left, first.right));
      }
    });
  }

  testWidgets('Sign In stays on the screen of a usual phone', (tester) async {
    await show(tester);
    expect(tester.getRect(find.byType(AfyaPrimaryButton)).bottom,
        lessThanOrEqualTo(914 - 24));
  });
}
