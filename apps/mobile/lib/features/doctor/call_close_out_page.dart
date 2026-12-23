// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/network/api_client.dart';
import '../../core/theme/care_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/widgets/doctor_widgets.dart';
import '../../core/widgets/motion.dart';
import 'agora_page.dart';
import 'doctor_cubit.dart';
import 'doctor_models.dart';
import 'doctor_pages.dart';

/// Required close-out after the Doctor ends a video call (product-owner
/// rule, 2026-11-13). It cannot be dismissed: the Doctor dispatches the Rx,
/// records why no Rx is needed, refers/escalates, or rejoins the call.
/// Every decision is recorded by the server, never by this screen alone.
class CallCloseOutPage extends StatefulWidget {
  const CallCloseOutPage({super.key, required this.appointment});
  final AppointmentDto appointment;

  /// The appointment from the loaded queue, or a bare one with just the id.
  static AppointmentDto resolve(BuildContext context, String appointmentId) {
    for (final a in context.read<DoctorCubit>().state.queue) {
      if (a is AppointmentDto && a.id == appointmentId) return a;
    }
    return AppointmentDto(
        id: appointmentId, status: 'IN_CONSULTATION', lifecycle: '');
  }

  @override
  State<CallCloseOutPage> createState() => _CallCloseOutPageState();
}

class _CallCloseOutPageState extends State<CallCloseOutPage> {
  bool busy = false;

  AppointmentDto get a => widget.appointment;

  void _closed(String message) {
    showMessage(context, message);
    Navigator.pop(context);
  }

  Future<void> _dispatchRx() async {
    final sent = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            builder: (_) =>
                ScannerPage(initialAppointment: a, closeOnDispatch: true)));
    if (sent == true && mounted) Navigator.pop(context);
  }

  Future<void> _record(Future<void> Function() call, String done) async {
    if (busy) return;
    setState(() => busy = true);
    final cubit = context.read<DoctorCubit>();
    try {
      await call();
      await cubit.loadAll();
      if (mounted) _closed(done);
    } catch (e) {
      if (!mounted) return;
      // A real conflict usually means the decision is already on the server
      // (recorded on another device, or by an attempt whose answer was
      // lost). Then nothing is left to do here and the page closes; before,
      // it could not be left at all (bug audit Care H5).
      if (e is ApiException && e.isConflict && await _alreadyClosed(cubit)) {
        if (mounted) {
          _closed('A decision is already recorded for this consultation.');
        }
        return;
      }
      if (mounted) {
        showError(context, e,
            conflict: 'A decision is already recorded for this consultation.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Whether the server shows this consultation as completed, from the
  /// reloaded queue or, if it is not there, its own summary.
  Future<bool> _alreadyClosed(DoctorCubit cubit) async {
    try {
      await cubit.loadAll();
    } catch (_) {}
    for (final q in cubit.state.queue) {
      if (q is AppointmentDto && q.id == a.id) return q.status == 'COMPLETED';
    }
    try {
      final summary = await cubit.repo.summary(a.id);
      return summary['status'] == 'COMPLETED';
    } catch (_) {
      return false;
    }
  }

  Future<void> _noRx() async {
    final reason = await askNoRxReason(context);
    if (reason == null || !mounted) return;
    final repo = context.read<DoctorCubit>().repo;
    await _record(() => repo.completeNoRx(a.id, reason),
        'Consultation completed — no prescription needed.');
  }

  void _rejoin() => Navigator.pushReplacement(
      context,
      MaterialPageRoute(
          builder: (_) =>
              AgoraPage(appointmentId: a.id, closeOutOnExit: true)));

  @override
  Widget build(BuildContext context) {
    return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            showMessage(context,
                'Record the prescription decision before leaving this consultation.');
          }
        },
        child: Scaffold(
            appBar: AppBar(
                automaticallyImplyLeading: false,
                title: const Text('Close consultation')),
            body: ListView(padding: const EdgeInsets.all(18), children: [
              Appear(
                  child: DoctorCard(
                      child: Column(children: [
                CircleAvatar(
                    radius: 30,
                    backgroundColor: context.care.noticeBg,
                    child: Icon(Icons.call_end,
                        size: 30, color: context.care.primaryDark)),
                const SizedBox(height: 12),
                Text('Video call ended',
                    style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        color: context.care.navy)),
                if (a.patientName != null) ...[
                  const SizedBox(height: 4),
                  Text(a.patientName!,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: context.care.slate)),
                ],
                const SizedBox(height: 10),
                Text(
                    'Record the prescription decision for this consultation before you continue.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 14, height: 1.4, color: context.care.slate)),
              ]))),
              const SizedBox(height: 16),
              Appear(
                  index: 1,
                  child: FilledButton.icon(
                      onPressed: busy ? null : _dispatchRx,
                      icon: const Icon(Icons.receipt_long),
                      label: const Text('Dispatch prescription'))),
              const SizedBox(height: 10),
              Appear(
                  index: 2,
                  child: OutlinedButton.icon(
                      onPressed: busy ? null : _noRx,
                      icon: const Icon(Icons.do_not_disturb_alt_outlined),
                      label: const Text('No prescription needed'))),
              const SizedBox(height: 18),
              Appear(
                  index: 3,
                  child: busy
                      ? const Center(child: CircularProgressIndicator())
                      : TextButton.icon(
                          onPressed: _rejoin,
                          icon: const Icon(Icons.videocam_outlined),
                          label: const Text('Call dropped? Rejoin call'))),
            ])));
  }
}
