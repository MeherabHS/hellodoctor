import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/data_rights_page.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/hold_to_confirm.dart';

import 'hold.dart';

/// Google Play: a signed-in patient can read the documents they agreed to
/// and ask for their account to be deleted from inside the app.
class _MemoryTokenStore implements TokenStore {
  final _values = <String, String>{};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async => _values[key] = value;
  @override
  Future<void> delete(String key) async => _values.remove(key);
  @override
  Future<void> clear() async => _values.clear();
}

void main() {
  late List<Map<String, dynamic>> stored;
  late List<Map<String, dynamic>> posted;
  late List<String> opened;
  late List<Object?> keys;

  Future<void> open(WidgetTester tester,
      {String type = 'ACCESS',
      Locale? locale,
      List<Map<String, dynamic>> earlier = const []}) async {
    stored = [...earlier];
    keys = [];
    posted = [];
    opened = [];
    tester.view.physicalSize = const Size(412, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (r, h) {
          if (r.path != '/patients/me/data-requests') {
            throw StateError('Unexpected request: ${r.method} ${r.path}');
          }
          if (r.method == 'POST') {
            final body = Map<String, dynamic>.from(r.data as Map);
            posted.add(body);
            keys.add(r.headers['Idempotency-Key']);
            stored.add({...body, 'status': 'SUBMITTED'});
          }
          h.resolve(
            Response(
              requestOptions: r,
              statusCode: 200,
              data: {'success': true, 'data': stored},
            ),
          );
        },
      ),
    );
    final auth = AuthCubit(
      ApiClient(dio: dio, tokenStore: _MemoryTokenStore()),
    );
    addTearDown(auth.close);
    await tester.pumpWidget(
      BlocProvider.value(
        value: auth,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: locale,
          home: DataRightsPage(
            initialType: type,
            onOpenPage: (page) => opened.add(page.path),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the documents the patient agreed to open from the page',
      (tester) async {
    await open(tester);
    for (final url in [
      'afyamkononi.app/privacy',
      'afyamkononi.app/terms',
      'afyamkononi.app/patient-consent',
      'afyamkononi.app/data-retention',
      'afyamkononi.app/account-deletion',
    ]) {
      await tester.tap(find.text(url));
    }
    expect(opened, [
      '/privacy',
      '/terms',
      '/patient-consent',
      '/data-retention',
      '/account-deletion',
    ]);
  });

  testWidgets('Delete account sends a deletion request without extra text',
      (tester) async {
    await open(tester, type: 'DELETION');
    expect(find.text('Delete my account'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('data-request-deletion-note')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('data-request-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Delete your account?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hold-cancel')));
    await tester.pumpAndSettle();
    expect(posted, isEmpty);

    await tester.tap(find.byKey(const ValueKey('data-request-submit')));
    await tester.pumpAndSettle();
    await holdFor(tester, HoldTime.medium.duration);
    expect(posted, isEmpty, reason: 'this one takes the longest hold');
    await tester.pump(const Duration(milliseconds: 300));
    await holdToConfirm(tester);

    expect(posted, [
      {'request_type': 'DELETION', 'details': defaultDeletionDetails},
    ]);
    expect(
      find.text('Request sent. You can follow it below.'),
      findsOneWidget,
    );
    expect(find.text('Delete my account · Submitted'), findsOneWidget);
  });

  testWidgets('other requests still need a description', (tester) async {
    await open(tester);
    expect(find.text('Request account deletion'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('data-request-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Tell us what you need.'), findsOneWidget);
    expect(posted, isEmpty);

    await tester.enterText(
      find.byKey(const ValueKey('data-request-details')),
      'Send me my records.',
    );
    await tester.tap(find.byKey(const ValueKey('data-request-submit')));
    await tester.pumpAndSettle();
    expect(posted, [
      {'request_type': 'ACCESS', 'details': 'Send me my records.'},
    ]);
  });

  // F8 (bug audit 2026-12-22): this page, including account deletion, was
  // English only.
  testWidgets('the page and its request statuses read in Kiswahili',
      (tester) async {
    await open(tester, type: 'DELETION', locale: const Locale('sw'));
    expect(find.text('Sheria na data yako'), findsOneWidget);
    expect(find.text('Omba kufutwa kwa akaunti'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('data-request-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Shikilia ili kuomba kufutwa'), findsNWidgets(2));
    await holdToConfirm(tester);
    expect(find.text('Futa akaunti yangu · Limetumwa'), findsOneWidget);
  });

  testWidgets('withdrawing consent needs a reason, then the longest hold',
      (tester) async {
    await open(tester, type: 'WITHDRAWAL');
    await tester.tap(find.byKey(const ValueKey('data-request-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Tell us what you need.'), findsOneWidget);
    expect(find.byType(HoldArea), findsNothing);

    await tester.enterText(
        find.byKey(const ValueKey('data-request-details')), 'I am moving.');
    await tester.tap(find.byKey(const ValueKey('data-request-submit')));
    await tester.pumpAndSettle();
    expect(tester.widget<HoldArea>(find.byType(HoldArea)).time, HoldTime.long);
    expect(posted, isEmpty);
    await holdToConfirm(tester);
    expect(posted, [
      {'request_type': 'WITHDRAWAL', 'details': 'I am moving.'},
    ]);
  });

  // Admins answer these requests now (product owner, 2026-12-28).
  testWidgets('the answer is shown, and a request is sent with its own key',
      (tester) async {
    await open(tester, earlier: [
      {
        'request_type': 'ACCESS',
        'details': 'Send me my records.',
        'status': 'COMPLETED',
        'response': 'We sent them to your email.',
      },
      {
        'request_type': 'CORRECTION',
        'details': 'My name is wrong.',
        'status': 'SUBMITTED',
        'response': null,
      },
    ]);
    expect(
        find.text('Our answer: We sent them to your email.'), findsOneWidget);
    expect(find.textContaining('Our answer:'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('data-request-details')), 'One more.');
    await tester.tap(find.byKey(const ValueKey('data-request-submit')));
    await tester.pumpAndSettle();
    expect(keys, [isNotEmpty]);
  });
}
