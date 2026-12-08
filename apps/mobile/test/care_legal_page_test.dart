import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/legal/care_legal_page.dart';
import 'package:hellodoctor_mobile/core/legal/legal_links.dart';

/// Google Play: a signed-in user can reach the privacy policy and ask for
/// their account to be deleted from inside the app.
void main() {
  test('each role sees the documents it agreed to', () {
    expect(careLegalPages(peer: false).map((p) => p.path), [
      '/doctor-privacy',
      '/privacy',
      '/doctor-terms',
      '/data-retention',
    ]);
    expect(careLegalPages(peer: true).map((p) => p.path), [
      '/peer-navigator-privacy',
      '/privacy',
      '/peer-terms',
      '/data-retention',
    ]);
    expect(accountDeletionPage.uri.toString(),
        'https://afyamkononi.app/account-deletion');
  });

  for (final peer in [false, true]) {
    testWidgets('${peer ? 'peer' : 'doctor'}: documents and account deletion',
        (tester) async {
      final opened = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: CareLegalPage(peer: peer, onOpen: (p) => opened.add(p.path)),
      ));
      await tester.pumpAndSettle();

      final pages = careLegalPages(peer: peer);
      for (final page in pages) {
        expect(find.text(page.title), findsOneWidget);
        expect(find.text(page.displayUrl), findsOneWidget);
        await tester.tap(find.byKey(ValueKey('care-legal-${page.path}')));
      }
      expect(opened, [for (final p in pages) p.path]);

      opened.clear();
      await tester.tap(find.byKey(const ValueKey('care-delete-account')));
      expect(opened, ['/account-deletion']);
    });
  }
}
