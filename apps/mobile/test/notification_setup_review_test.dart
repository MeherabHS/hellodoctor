// Bug audit Care M6 (2026-12-22): notification setup waited for the
// first-login onboarding, which only shows for approved accounts, so a
// doctor still under review never registered for push (not even for the
// approval notice).
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/onboarding/account_onboarding_gate.dart';

import 'doctor_cubit_test.dart' show StubDoctorRepository;

ProfileDto _profile({required bool verified}) => ProfileDto(
    name: 'Dr. Review (test)',
    license: 'KMPDC-1',
    hospital: 'Kisumu County Hospital',
    specialty: 'General Practice',
    verificationStatus: verified ? 'VERIFIED' : 'PENDING_REVIEW',
    qualifications: const ['MBChB']);

void main() {
  setUp(() => AccountOnboardingGate.showing.value = null);

  test('a doctor under review may set up notifications', () async {
    final cubit = DoctorCubit(StubDoctorRepository());
    addTearDown(cubit.close);
    final ready = notificationSetupMayStart(cubit);
    cubit.emit(DoctorState(profile: _profile(verified: false)));
    await expectLater(ready.timeout(const Duration(seconds: 1)), completes);
  });

  test('an approved doctor still waits for the onboarding to close', () async {
    final cubit = DoctorCubit(StubDoctorRepository());
    addTearDown(cubit.close);
    var started = false;
    notificationSetupMayStart(cubit).then((_) => started = true);
    cubit.emit(DoctorState(profile: _profile(verified: true)));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(started, isFalse);
    AccountOnboardingGate.showing.value = false;
    await Future<void>.delayed(Duration.zero);
    expect(started, isTrue);
  });
}
