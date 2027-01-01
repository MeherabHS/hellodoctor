// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import '../../core/network/api_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'agora_page.dart';
import 'doctor_cubit.dart';
import 'doctor_models.dart';
import 'doctor_pages.dart';

/// Required close-out after the Doctor ends a video call (product-owner
/// rule, 2026-11-13). It cannot be dismissed: the Doctor sends the Rx right
/// here (2026-12-24; before, it opened Smart Rx), records why no Rx is
/// needed, or rejoins the call. Only a visit the patient never joined can be
/// left without one: the server takes no decision for it. Every decision is recorded by the server,
/// never by this screen alone. The prescription itself is [ScannerPage]'s, so
/// photographing, retrying and sending follow the same rules everywhere.
class CallCloseOutPage extends StatefulWidget {
  const CallCloseOutPage(
      {super.key, required this.appointment, this.callEndTold = true});
  final AppointmentDto appointment;

  /// Whether the server confirmed that the Doctor ended the call. If not,
  /// this page keeps telling it: an empty room it takes for a dropped call
  /// may be closed for only 3 minutes, too short to write a prescription.
  final bool callEndTold;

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

  /// The server refused the decision: nothing took place to decide on.
  bool _nothingToClose = false;

  AppointmentDto get a => widget.appointment;

  static const _retryEvery = Duration(seconds: 15);
  Timer? _telling;

  @override
  void initState() {
    super.initState();
    if (widget.callEndTold) return;
    _telling = Timer.periodic(_retryEvery, (_) => _tellCallEnded());
    unawaited(_tellCallEnded());
  }

  @override
  void dispose() {
    _telling?.cancel();
    super.dispose();
  }

  Future<void> _tellCallEnded() async {
    try {
      await context.read<DoctorCubit>().repo.endCall(a.id);
      _telling?.cancel();
    } catch (e) {
      // A refusal is final; no answer, a busy server or a renewed session is
      // tried again.
      if (e is ApiException && (e.isConflict || e.status == 404)) {
        _telling?.cancel();
      }
    }
  }

  void _closed(String message) {
    showMessage(context, message);
    Navigator.pop(context);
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
      if (!mounted) return;
      if (e is ApiException && e.isConflict) {
        setState(() => _nothingToClose = true);
      }
      showError(context, e);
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
  Widget build(BuildContext context) => ScannerPage(
      initialAppointment: a,
      closeOnDispatch: true,
      afterCall: RxAfterCall(
          busy: busy,
          onNoRx: _noRx,
          onRejoin: _rejoin,
          nothingToClose: _nothingToClose,
          onLeave: () => _closed(
              'This visit stays open. If the patient does not come, it is '
              'marked as missed by itself.'),
          onAlreadyDecided: () => _closed(
              'A decision is already recorded for this consultation.')));
}
