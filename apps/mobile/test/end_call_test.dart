// Product owner decision (2026-12-23): the Doctor's End call tells the server
// the call ended normally, before leaving, so the empty room afterwards is not
// flagged as an interrupted call that needs review.
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/video/join_eligibility.dart';
import 'package:hellodoctor_mobile/core/widgets/hold_to_confirm.dart';
import 'package:hellodoctor_mobile/dev/preview_agora_engine.dart';
import 'package:hellodoctor_mobile/features/doctor/agora_page.dart';
import 'package:hellodoctor_mobile/features/doctor/call_close_out_page.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'hold.dart';

class _NoopStore implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

class _CallRepo extends DoctorRepository {
  _CallRepo() : super(ApiClient(dio: Dio(), tokenStore: _NoopStore()));
  final ended = <String>[];

  @override
  Future<JoinEligibility> joinEligibility(String id) async {
    final now = DateTime.now().toUtc();
    return JoinEligibility(
        eligible: true,
        reason: 'OK',
        joinOpenAt: now,
        joinCloseAt: now.add(const Duration(minutes: 20)),
        serverTime: now,
        clockOffset: Duration.zero);
  }

  @override
  Future<Json> rtcToken(String id) async => {
        'app_id': 'preview',
        'channel_name': 'preview',
        'token': 'preview',
        'uid': 1,
        'expires_in': 3600,
      };

  @override
  Future<void> endCall(String id) async => ended.add(id);
}

void main() {
  testWidgets('ending a consultation call tells the server first',
      (tester) async {
    final repo = _CallRepo();
    final cubit = DoctorCubit(repo);
    addTearDown(cubit.close);
    // Above the app, as in the real one: the close-out page needs it too.
    await tester.pumpWidget(BlocProvider.value(
        value: cubit,
        child: MaterialApp(
            home: AgoraPage(
                appointmentId: 'a1',
                engine: PreviewAgoraEngine(),
                requestPermissions: () async => true))));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(repo.ended, isEmpty);

    // A tap only asks; letting go early, or "Keep talking", stays in the call.
    await tester.tap(find.byIcon(Icons.call_end));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('End this call?'), findsOneWidget);
    await tester.tap(find.byType(HoldToConfirm));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Keep holding until it fills'), findsWidgets);
    await tester.tap(find.text('Keep talking'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('End this call?'), findsNothing);
    expect(repo.ended, isEmpty);
    // So does the phone's back button.
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('End this call?'), findsOneWidget);
    expect(repo.ended, isEmpty);

    await holdToConfirm(tester, open: false);
    expect(repo.ended, ['a1']);
    // The page after the call follows, already knowing the server was told.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    final closeOut =
        tester.widget<CallCloseOutPage>(find.byType(CallCloseOutPage));
    expect(closeOut.callEndTold, isTrue);
    expect(repo.ended, ['a1']);
  });
}
