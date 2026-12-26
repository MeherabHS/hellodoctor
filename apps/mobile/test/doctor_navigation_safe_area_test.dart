import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/home/consultation_history_tab.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';

// Layout tests mount the actual signed-in shell; service loading is separate.
class LayoutDoctorCubit extends DoctorCubit {
  LayoutDoctorCubit(super.repo);
  @override
  Future<void> loadAll() async {}
}

class LayoutNotificationCubit extends NotificationCubit {
  LayoutNotificationCubit(super.repo);
  @override
  Future<void> load() async {}
}

void main() {
  for (final width in [320.0, 360.0, 412.0]) {
    for (final inset in [0.0, 24.0, 34.0, 48.0]) {
      testWidgets('Doctor navigation stays usable at ${width}dp / $inset inset',
          (tester) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = FakeViewPadding(bottom: inset);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPadding);
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

        final api = ApiClient(dio: Dio());
        addTearDown(api.dispose);
        await tester.pumpWidget(MultiBlocProvider(providers: [
          BlocProvider<DoctorCubit>(
              create: (_) => LayoutDoctorCubit(DoctorRepository(api))),
          BlocProvider<NotificationCubit>(
              create: (_) =>
                  LayoutNotificationCubit(NotificationRepository(api))),
        ], child: const MaterialApp(home: DoctorShell())));
        await tester.pumpAndSettle();

        final nav = find.byType(DoctorBottomNav);
        expect(nav, findsOneWidget);
        expect(tester.getRect(nav).bottom, 800 - inset);
        // Inactive tabs are icon-only (label in the tooltip); the active tab
        // shows its label inside the capsule.
        expect(find.descendant(of: nav, matching: find.text('Home')),
            findsOneWidget);
        for (final label in [
          'Home',
          'Appointments',
          'Chats',
          'History',
          'More'
        ]) {
          final item =
              find.descendant(of: nav, matching: find.byTooltip(label));
          expect(item, findsOneWidget);
          expect(tester.getRect(item).bottom, lessThanOrEqualTo(800 - inset));
        }
        for (final target in find
            .descendant(of: nav, matching: find.byType(InkWell))
            .evaluate()) {
          expect(tester.getSize(find.byWidget(target.widget)).height,
              greaterThanOrEqualTo(48));
        }

        await tester
            .tap(find.descendant(of: nav, matching: find.byTooltip('History')));
        // The history list loads from a server this harness does not have;
        // its spinner never settles, so pump a few frames instead.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        // History, not Appointments: opening Appointments starts a live
        // queue refresh, which this layout-only harness has no server for.
        expect(find.byType(ConsultationHistoryTab), findsOneWidget);
        expect(tester.getRect(nav).bottom, 800 - inset);
        expect(tester.takeException(), isNull);
      });
    }
  }

  // Found on the emulator (2026-12-22): the floating bar covered the end of
  // every tab list, so the last row could not be scrolled clear of it.
  testWidgets('the last rows of Home and More scroll clear of the bar',
      (tester) async {
    tester.view.physicalSize = const Size(412, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    final api = ApiClient(dio: Dio());
    addTearDown(api.dispose);
    await tester.pumpWidget(MultiBlocProvider(providers: [
      BlocProvider<DoctorCubit>(
          create: (_) => LayoutDoctorCubit(DoctorRepository(api))),
      BlocProvider<NotificationCubit>(
          create: (_) => LayoutNotificationCubit(NotificationRepository(api))),
    ], child: const MaterialApp(home: DoctorShell())));
    await tester.pumpAndSettle();

    Future<void> expectClearAtEnd(String last) async {
      await tester.drag(find.byType(ListView).first, const Offset(0, -4000));
      await tester.pumpAndSettle();
      final barTop = tester.getRect(find.byType(DoctorBottomNav)).top;
      expect(tester.getRect(find.text(last)).bottom, lessThanOrEqualTo(barTop));
      expect(find.text(last).hitTestable(), findsOneWidget);
    }

    await expectClearAtEnd('Consultation History');
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await expectClearAtEnd('Log out');
    expect(tester.takeException(), isNull);
  });
}
