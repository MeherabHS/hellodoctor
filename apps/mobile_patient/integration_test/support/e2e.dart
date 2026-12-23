// Helpers for the on-device end-to-end tests (see integration_test/README.md).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Unique per run, so repeated runs never collide on email or phone.
/// Set E2E_RUN to replay a run's accounts in a later test file.
String e2eRunId() {
  const fixed = String.fromEnvironment('E2E_RUN');
  if (fixed.isNotEmpty) return fixed;
  return (DateTime.now().millisecondsSinceEpoch % 1000000)
      .toString()
      .padLeft(6, '0');
}

/// Pumps until [finder] matches or [timeout] passes (real network, so no
/// pumpAndSettle: spinners and polling never settle).
Future<void> pumpUntil(WidgetTester tester, Finder finder,
    {Duration timeout = const Duration(seconds: 30)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finder.evaluate().isNotEmpty) return;
  }
  throw TestFailure(
      'Timed out after ${timeout.inSeconds}s waiting for $finder');
}

/// Pumps until any of [finders] matches (for screens that appear only once,
/// such as the first-run tour).
Future<void> pumpUntilAny(WidgetTester tester, List<Finder> finders,
    {Duration timeout = const Duration(seconds: 30)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finders.any((f) => f.evaluate().isNotEmpty)) return;
  }
  throw TestFailure('Timed out after ${timeout.inSeconds}s waiting for any '
      'of $finders');
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await findOrScroll(tester, finder);
  await hideKeyboard(tester);
  await _reveal(tester, finder.first);
  await tester.pump(const Duration(milliseconds: 200));
  await tester.tap(finder.first, warnIfMissed: false);
  await tester.pump(const Duration(milliseconds: 300));
}

/// Waits for [finder]; if it has not appeared, scrolls the screen's list
/// down until it does (rows far down a list are not built until scrolled
/// to).
Future<void> findOrScroll(WidgetTester tester, Finder finder) async {
  try {
    await pumpUntil(tester, finder, timeout: const Duration(seconds: 6));
    return;
  } on TestFailure {
    final lists = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down);
    if (lists.evaluate().isEmpty) rethrow;
    await tester.scrollUntilVisible(finder, 250,
        scrollable: lists.last, maxScrolls: 40);
  }
}

Future<void> tapText(WidgetTester tester, String text) =>
    _tap(tester, find.text(text));

Future<void> tapKey(WidgetTester tester, String key) =>
    _tap(tester, find.byKey(ValueKey(key)));

Future<void> tapIcon(WidgetTester tester, IconData icon) =>
    _tap(tester, find.byIcon(icon));

Future<void> tapTooltip(WidgetTester tester, String tooltip) =>
    _tap(tester, find.byTooltip(tooltip));

/// The text field that [label] belongs to. Labels are plain or rich text
/// ("Full name *") and sit inside or above their field, so this walks up from
/// the label to the nearest widget that holds exactly one text field.
Element? _fieldFor(String label) {
  final pattern = RegExp('^${RegExp.escape(label)}( \\*)?\$');
  final labels = find
      .byWidgetPredicate(
          (w) => w is RichText ? pattern.hasMatch(w.text.toPlainText()) : false)
      .evaluate();
  for (final shown in labels) {
    Element? field;
    shown.visitAncestorElements((ancestor) {
      final fields = find
          .descendant(
              of: find.byElementPredicate((e) => identical(e, ancestor)),
              matching: find.byType(TextField))
          .evaluate()
          .toList();
      if (fields.length == 1) field = fields.single;
      return fields.isEmpty;
    });
    if (field != null) return field;
  }
  return null;
}

Future<void> enterField(WidgetTester tester, String label, String value,
    {Duration timeout = const Duration(seconds: 30)}) async {
  final end = DateTime.now().add(timeout);
  Element? field;
  while ((field = _fieldFor(label)) == null) {
    if (DateTime.now().isAfter(end)) {
      throw TestFailure('No text field labelled "$label"');
    }
    await tester.pump(const Duration(milliseconds: 200));
  }
  final target = find.byElementPredicate((e) => identical(e, field));
  await _reveal(tester, target);
  await tester.pump(const Duration(milliseconds: 200));
  await tester.enterText(target, value);
  await tester.pump(const Duration(milliseconds: 200));
}

/// The code the throwaway server returns in development mode, as the app
/// shows it ("Development code: 123456").
Future<String> developmentCode(WidgetTester tester) async {
  final shown = find.textContaining('Development code:');
  await pumpUntil(tester, shown);
  final text = (tester.widget<Text>(shown.first).data ?? '');
  final code = RegExp(r'(\d{4,8})').firstMatch(text)?.group(1);
  if (code == null) throw TestFailure('No development code in "$text"');
  return code;
}

/// Scrolls [finder] into view only when it is off screen. Scrolling a
/// target that is already visible can move a sideways pager (the first-run
/// tour) to another page.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  final view = tester.view;
  final size = view.physicalSize / view.devicePixelRatio;
  // The part of the screen the keyboard leaves free.
  final screen = Offset.zero &
      Size(size.width,
          size.height - view.viewInsets.bottom / view.devicePixelRatio);
  final rect = tester.getRect(finder);
  // On screen and not covered (by the floating bottom bar, for one).
  if (screen.contains(rect.topLeft) &&
      screen.contains(rect.bottomRight) &&
      finder.hitTestable().evaluate().isNotEmpty) {
    return;
  }
  await tester.ensureVisible(finder);
}

/// Prints the words on screen, so a failed run shows where it stopped.
void dumpScreen() {
  final words = find
      .byType(Text)
      .evaluate()
      .map((e) => (e.widget as Text).data)
      .whereType<String>()
      .take(40)
      .join(' | ');
  debugPrint('E2E on screen: $words');
}

/// Pumps until [finder] no longer matches (a route was pushed over it or
/// the widget went away).
Future<void> pumpUntilGone(WidgetTester tester, Finder finder,
    {Duration timeout = const Duration(seconds: 30)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finder.evaluate().isEmpty) return;
  }
  throw TestFailure('Still showing after ${timeout.inSeconds}s: $finder');
}

/// Closes the keyboard, as a person would before tapping a button: with it
/// open, the target can sit under it and the screen shifts while it is
/// scrolled into view. Waits until the keyboard has fully gone.
Future<void> hideKeyboard(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final end = DateTime.now().add(const Duration(seconds: 3));
  do {
    await tester.pump(const Duration(milliseconds: 150));
  } while (tester.view.viewInsets.bottom > 0 && DateTime.now().isBefore(end));
  await tester.pump(const Duration(milliseconds: 150));
}
