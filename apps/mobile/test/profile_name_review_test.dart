import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/validation/person_name.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';

import 'fake_server.dart';

/// A verified doctor's new name waits for an Admin (product owner,
/// 2026-12-28). The server goes on sending the name patients see, and the
/// waiting one as `pending_name`.
const _now = 'Dr. Amani Rehearsal', _next = 'Dr. Amani Rehearsal Mwangi';
const _note = 'Your new name "$_next" is being checked against the KMPDC '
    'register. Patients see your current name until then.';

Map<String, Object?> _profile({String name = _now, String? pending}) => {
      'user_id': 'u1',
      'full_name': name,
      'license_number': 'A12345',
      'primary_specialty': 'General Practice',
      'professional_verification_status': 'VERIFIED',
      'qualifications': ['MBChB'],
      'pending_name': pending,
    };

Future<FakeServer> _open(WidgetTester tester, {String? pending}) async {
  await tester.binding.setSurfaceSize(const Size(360, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final server = FakeServer()
    ..answers['GET /doctor/profile'] = _profile(pending: pending);
  await tester.pumpWidget(BlocProvider<DoctorCubit>(
      create: (_) => DoctorCubit(DoctorRepository(server.api)),
      child: MaterialApp(
          theme: DoctorTokens.doctorTheme(), home: const ProfilePage())));
  await tester.pumpAndSettle();
  return server;
}

Future<void> _save(WidgetTester tester, String name) async {
  await tester.enterText(find.widgetWithText(TextField, _now), name);
  await tester.tap(find.text('Save profile'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('a new name is sent for review and shown as waiting',
      (tester) async {
    final server = await _open(tester);
    expect(find.text(_note), findsNothing);
    server.answers['PATCH /doctor/profile'] = {
      'updated': false,
      'pending_name': _next
    };
    server.answers['GET /doctor/profile'] = _profile(pending: _next);
    await _save(tester, _next);
    expect(server.bodies, contains(equals({'full_name': _next})));
    expect(find.text('Your new name was sent for review.'), findsOneWidget);
    expect(find.text('Profile updated.'), findsNothing);
    expect(find.text(_note), findsOneWidget);
    expect(find.widgetWithText(TextField, _now), findsOneWidget,
        reason: 'the field shows the name patients see');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a name saved at once says so', (tester) async {
    final server = await _open(tester);
    server.answers['PATCH /doctor/profile'] = {
      'updated': true,
      'pending_name': null
    };
    server.answers['GET /doctor/profile'] = _profile(name: _next);
    await _save(tester, _next);
    expect(find.text('Profile updated.'), findsOneWidget);
    expect(find.textContaining('is being checked'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a name with a number is not sent, the name of today is',
      (tester) async {
    final server = await _open(tester);
    final before = server.asked.length;
    await _save(tester, 'coolboy76');
    expect(find.text(personNameProblem), findsOneWidget);
    expect(server.asked, hasLength(before));
    await tester.pumpWidget(const SizedBox());

    // From before the rule: it stays, and saving it again is no mistake.
    final old = FakeServer()
      ..answers['GET /doctor/profile'] = _profile(name: 'Dr. Two 2')
      ..answers['PATCH /doctor/profile'] = {
        'updated': true,
        'pending_name': null
      };
    await tester.pumpWidget(BlocProvider<DoctorCubit>(
        create: (_) => DoctorCubit(DoctorRepository(old.api)),
        child: MaterialApp(
            theme: DoctorTokens.doctorTheme(), home: const ProfilePage())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save profile'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(old.bodies, contains(equals({'full_name': 'Dr. Two 2'})));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a name stops at the 120 letters the server takes',
      (tester) async {
    final server = await _open(tester, pending: _next);
    expect(find.text(_note), findsOneWidget, reason: 'also after a restart');
    server.answers['PATCH /doctor/profile'] = {
      'updated': true,
      'pending_name': null
    };
    await _save(tester, 'a' * 150);
    expect(server.bodies, contains(equals({'full_name': 'a' * 120})));
    await tester.pumpWidget(const SizedBox());
  });
}
