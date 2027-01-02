// The Care sign-in page with its real session logic: the password goes as
// typed, a wrong code keeps the code step, and "back" returns to the form.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';

import 'fake_server.dart';

void main() {
  testWidgets('the password goes as typed; a wrong code asks again',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final server = FakeServer()
      ..answers.addAll({
        'POST /auth/care/login': {
          'session_token': 'challenge-1',
          'requires_otp': true
        },
        'POST /auth/care/verify-otp': 401,
      });
    final auth = AuthCubit(server.api);
    addTearDown(auth.close);
    await tester.pumpWidget(MaterialApp(
        theme: DoctorTokens.doctorTheme(),
        home: BlocProvider.value(value: auth, child: LoginPage(auth: auth))));
    Future<void> pass() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await pass();
    await tester.enterText(
        find.byType(TextField).at(0), ' doctor@example.test ');
    await tester.enterText(find.byType(TextField).at(1), ' Two words 2026! ');
    await tester.tap(find.text('Sign In').last);
    await pass();
    expect(server.asked, ['POST /auth/care/login']);
    final sent = server.bodies.single as Map;
    expect(sent['email'], 'doctor@example.test');
    expect(sent['password'], ' Two words 2026! ');

    await tester.enterText(find.byType(TextField), '000000');
    await tester.tap(find.text('Verify and sign in'));
    await pass();
    expect(server.asked, hasLength(2));
    expect(find.text('That code did not work. Check it and try again.'),
        findsOneWidget);
    final newCode = find.byKey(const ValueKey('code-send-new'));
    expect(newCode, findsNothing);
    expect(
        find.textContaining('Then you can ask for a new one.'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await tester.ensureVisible(find.text('Verify and sign in'));
      await tester.tap(find.text('Verify and sign in'));
      await pass();
    }
    expect(find.text('No tries left for this code. Send a new one.'),
        findsOneWidget);
    expect(find.textContaining('Code expires'), findsNothing);
    expect(find.textContaining('Send a new code in'), findsOneWidget);
    expect(find.text('Verify and sign in'), findsOneWidget);

    auth.restartLogin();
    await pass();
    expect(find.text('Verify and sign in'), findsNothing);
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 2));
  });
}
