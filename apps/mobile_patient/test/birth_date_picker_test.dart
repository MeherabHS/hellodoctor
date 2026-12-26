import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/birth_date_picker.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/patient_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/profile_completion_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/add_dependent_sheet.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_edit_sheet.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// Taps through the open calendar: the year from the list, the 15th, OK.
Future<void> chooseBirthDate(WidgetTester tester) async {
  await tester.scrollUntilVisible(find.text('2001'), -120,
      scrollable: find.descendant(
          of: find.byType(YearPicker), matching: find.byType(Scrollable)));
  await tester.pumpAndSettle();
  await tester.tap(find.text('2001'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('15'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('OK'));
  await tester.pumpAndSettle();
}

/// The calendar opens on today, not on an invented date such as 1 January
/// 1996 (product owner, 2026-12-26), in every form that asks for one.
void main() {
  final today = DateUtils.dateOnly(DateTime.now());
  final chosen = birthDateText(DateTime(2001, today.month, 15));
  const missing = 'Select your date of birth.';

  final api = ApiClient(
      dio: Dio()
        ..interceptors.add(InterceptorsWrapper(
            onRequest: (r, h) => h.reject(DioException(requestOptions: r)))));
  final profiles = ProfileRepository(api);

  DatePickerDialog calendar(WidgetTester tester) =>
      tester.widget(find.byType(DatePickerDialog));

  /// The date in the field with the text [hint] or label.
  String dateIn(WidgetTester tester, Finder field) =>
      tester.widget<TextField>(field).controller!.text;

  Future<void> open(WidgetTester tester, Finder field) async {
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.tap(field);
    await tester.pumpAndSettle();
  }

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(411, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home));
    await tester.pumpAndSettle();
  }

  Widget opener(void Function(BuildContext) open) => Builder(
      builder: (context) => Scaffold(
          body: TextButton(
              onPressed: () => open(context), child: const Text('open'))));

  /// Opens on today with the years; OK alone is no answer; a chosen date is,
  /// and is where the calendar opens the next time.
  Future<void> check(WidgetTester tester, Finder field) async {
    expect(dateIn(tester, field), isEmpty);
    await open(tester, field);
    expect(calendar(tester).initialDate, today);
    expect(calendar(tester).lastDate, today);
    expect(find.byType(YearPicker), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(dateIn(tester, field), isEmpty);
    expect(find.text(missing), findsOneWidget);

    await open(tester, field);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(dateIn(tester, field), isEmpty);

    await open(tester, field);
    await chooseBirthDate(tester);
    expect(dateIn(tester, field), chosen);
    expect(find.text(missing), findsNothing);

    await open(tester, field);
    expect(calendar(tester).initialDate, DateTime.parse(chosen));
    expect(find.byType(YearPicker), findsNothing);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(dateIn(tester, field), chosen);
  }

  testWidgets('sign-up', (tester) async {
    final auth = AuthCubit(api);
    addTearDown(auth.close);
    await pump(tester, AuthEntryPage(auth: auth));
    await tester.ensureVisible(find.text('Create an account'));
    await tester.tap(find.text('Create an account'));
    await tester.pumpAndSettle();
    await check(
        tester,
        find.descendant(
            of: find.byWidgetPredicate(
                (w) => w is PatientField && w.label == 'Date of birth'),
            matching: find.byType(TextField)));
  });

  testWidgets('completing a profile', (tester) async {
    final cubit = ProfileCubit(profiles);
    addTearDown(cubit.close);
    await pump(
        tester,
        BlocProvider.value(
            value: cubit, child: ProfileCompletionPage(onComplete: () {})));
    await check(
        tester, find.byWidgetPredicate((w) => w is TextField && w.readOnly));
  });

  testWidgets('editing a profile opens on the date that is there',
      (tester) async {
    final cubit = ProfileCubit(profiles);
    addTearDown(cubit.close);
    await pump(
        tester,
        BlocProvider.value(
            value: cubit,
            child: opener((context) => showProfileEditSheet(
                context,
                const PatientProfileDto(
                    id: 'p1',
                    userId: 'u1',
                    fullName: 'Amina Otieno',
                    dateOfBirth: '1999-02-01',
                    gender: 'FEMALE')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, '1999-02-01');
    await open(tester, field);
    expect(calendar(tester).initialDate, DateTime(1999, 2));
    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '1999-02-20'), findsOneWidget);
  });

  testWidgets('a family member may be born today', (tester) async {
    final cubit = FamilyProfilesCubit(FamilyProfilesRepository(api));
    addTearDown(cubit.close);
    await pump(
        tester,
        BlocProvider.value(
            value: cubit, child: opener((c) => showAddDependentSheet(c))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate((w) => w is TextField && w.readOnly);
    await open(tester, field);
    expect(calendar(tester).initialDate, today);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(dateIn(tester, field), birthDateText(today));
  });
}
