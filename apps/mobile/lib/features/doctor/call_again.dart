// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/video/call_in_progress.dart';
import '../../core/video/join_eligibility.dart';
import 'doctor_cubit.dart';
import 'doctor_pages.dart';

/// When Android closed the app during a consultation call, the next opening
/// leads back to it in one tap, for as long as the server keeps it open.
Future<void> offerCallAgain(BuildContext context) async {
  final id = await CallInProgress.interrupted();
  if (id == null || !context.mounted) return;
  try {
    final repo = context.read<DoctorCubit>().repo;
    if (!joinIsOpen(await repo.joinEligibility(id))) {
      return await CallInProgress.ended();
    }
  } catch (_) {
    return; // No connection yet: the next opening asks again.
  }
  if (!context.mounted) return;
  final back = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
            title: const Text('Your call is still open'),
            content: const Text(
                'The app was closed during your consultation. You can go back to it now.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: const Text('Not now')),
              FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('Return to call')),
            ],
          ));
  if (back != true) return CallInProgress.ended();
  // Leaving it leads to the prescription, as after any call.
  if (context.mounted) openConsultationCall(context, id, closeOutOnExit: true);
}
