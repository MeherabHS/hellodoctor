// Product owner decision (2026-12-23): the Doctor's End call tells the server
// the call ended normally, before leaving, so the empty room afterwards is not
// flagged as an interrupted call that needs review.
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/video/join_eligibility.dart';
import 'package:hellodoctor_mobile/dev/preview_agora_engine.dart';
import 'package:hellodoctor_mobile/features/doctor/agora_page.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';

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
    await tester.pumpWidget(MaterialApp(
        home: BlocProvider.value(
            value: cubit,
            child: AgoraPage(
                appointmentId: 'a1',
                engine: PreviewAgoraEngine(),
                requestPermissions: () async => true))));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(repo.ended, isEmpty);

    await tester.tap(find.byIcon(Icons.call_end));
    await tester.pump();
    expect(repo.ended, ['a1']);
    // Let the page finish leaving before the test ends.
    await tester.pump(const Duration(seconds: 1));
  });
}
