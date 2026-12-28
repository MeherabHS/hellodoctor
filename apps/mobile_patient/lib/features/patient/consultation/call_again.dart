// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../../core/video/call_in_progress.dart';
import '../../../l10n/app_localizations.dart';
import '../booking/booking_repository.dart';
import '../booking/join_eligibility.dart';
import '../booking/waiting_room_page.dart';
import '../home/home_models.dart';
import '../profile/family_profiles_cubit.dart';
import 'appointment_destination.dart';

/// When Android closed the app during a consultation call, the next opening
/// leads back to it in one tap, for as long as the server keeps it open.
Future<void> offerCallAgain(
  BuildContext context, {
  required BookingRepository repo,
  required FamilyProfilesCubit familyProfilesCubit,
  String? Function()? myUserId,
}) async {
  final id = await CallInProgress.interrupted();
  if (id == null || !context.mounted) return;
  final AppointmentSummaryDto appointment;
  try {
    appointment = await repo.appointmentSummary(id);
    final live = destinationFor(appointment.status,
            lapsed: appointment.lapsed, chat: appointment.modality == 'CHAT') ==
        AppointmentDestinationKind.waitingRoom;
    if (!live || !joinIsOpen(await repo.joinEligibility(id))) {
      return await CallInProgress.ended();
    }
  } catch (_) {
    return; // No connection yet: the next opening asks again.
  }
  if (!context.mounted) return;
  final t = AppLocalizations.of(context);
  final back = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
            title: Text(t.callAgainTitle),
            content: Text(t.callAgainBody),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(t.callAgainLater)),
              FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(t.callAgainJoin)),
            ],
          ));
  if (back != true) return CallInProgress.ended();
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => WaitingRoomPage(
          appointment: appointment,
          repo: repo,
          familyProfilesCubit: familyProfilesCubit,
          myUserId: myUserId?.call(),
          joinNow: true)));
}
