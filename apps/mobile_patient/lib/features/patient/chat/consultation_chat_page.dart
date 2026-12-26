// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/screen_refresh.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../l10n/app_localizations.dart';
import '../booking/booking_repository.dart';
import '../booking/pre_consult_intake_modal.dart';
import '../consultation/post_consultation_page.dart';
import '../home/home_models.dart';
import '../profile/family_profiles_cubit.dart';
import 'chat_models.dart';
import 'chat_repository.dart';
import 'consultation_status_page.dart';
import 'patient_chat_page.dart';

/// A consultation's chat, opened by one tap (product owner, 2026-12-26):
/// straight to the text box, or, for a chat booked for later, to a friendly
/// note that says when it unlocks. It unlocks by itself while it is open.
class ConsultationChatPage extends StatefulWidget {
  const ConsultationChatPage(
      {super.key,
      required this.appointment,
      required this.repo,
      required this.familyProfilesCubit,
      this.isCurrent = false,
      this.myUserId});
  final AppointmentSummaryDto appointment;

  /// The server gave [appointment] moments ago; false for a copy saved on the
  /// phone, whose server clock has stopped.
  final bool isCurrent;
  final BookingRepository repo;
  final FamilyProfilesCubit familyProfilesCubit;
  final String? myUserId;
  @override
  State<ConsultationChatPage> createState() => _ConsultationChatPageState();
}

class _ConsultationChatPageState extends State<ConsultationChatPage> {
  late final ChatRepository _chats =
      ChatRepository(widget.repo.api, connectivity: widget.repo.connectivity);
  late ChatConversationDto? _conversation =
      _chats.savedConversation(widget.appointment.id);

  /// The server's latest word on the booking, once it has answered.
  late AppointmentSummaryDto? _answer =
      widget.isCurrent ? widget.appointment : null;
  bool _noChat = false;
  String? _error;
  bool _loading = false;
  Timer? _unlock;
  late final ScreenRefresh _refresh;

  AppointmentSummaryDto get _booking => _answer ?? widget.appointment;
  DateTime? get _opensAt => _booking.chatOpensAt(saved: _answer == null);

  @override
  void initState() {
    super.initState();
    _refresh = ScreenRefresh(_load,
        interval: const Duration(seconds: 30),
        networkChanges: widget.repo.connectivity?.changes,
        hasError: () => _error != null,
        // An open chat fetches its own messages.
        enabled: () => _opensAt != null);
    _planUnlock();
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refresh.attach(context);
  }

  @override
  void dispose() {
    _unlock?.cancel();
    _refresh.dispose();
    super.dispose();
  }

  /// Opens the chat the moment its time comes, and says so.
  void _planUnlock() {
    _unlock?.cancel();
    if (_opensAt == null) return;
    final wait = _booking.untilChatOpens(saved: _answer == null);
    _unlock = Timer(wait + const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() {});
      if (_opensAt != null) return _planUnlock();
      final l = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(l.chatNowOpen(widget.appointment.doctorDisplayName))));
      unawaited(_load());
    });
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final (booking, conversation) = await (
        widget.repo.appointmentSummary(widget.appointment.id),
        _chats.conversationForAppointment(widget.appointment.id),
      ).wait;
      if (!mounted) return;
      setState(() {
        _answer = booking;
        _conversation = conversation;
        _error = null;
      });
      _planUnlock();
    } on ParallelWaitError catch (failed) {
      if (!mounted) return;
      final (booking, conversation) =
          failed.values as (AppointmentSummaryDto?, ChatConversationDto?);
      final (AsyncError? a, AsyncError? b) = failed.errors;
      final error = (b ?? a)!.error;
      setState(() {
        // The half that did answer still counts.
        _answer = booking ?? _answer;
        _conversation = conversation ?? _conversation;
        _noChat = error is ApiException && error.status == 404;
        _error = error is ApiException
            ? error.userMessage
            : AppLocalizations.of(context).chatUnableToOpen;
      });
    } finally {
      _loading = false;
    }
  }

  void _upload() => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => PreConsultIntakeModal(
          doctorName: widget.appointment.doctorDisplayName,
          appointmentId: widget.appointment.id,
          repo: widget.repo));

  void _summary() => Navigator.push(
      context,
      MaterialPageRoute<void>(
          builder: (_) => PostConsultationPage(
              appointment: widget.appointment,
              clinicalOutcome: _booking.clinicalOutcome ??
                  widget.appointment.clinicalOutcome,
              completedAt: DateTime.tryParse(
                  _booking.completedAt ?? widget.appointment.completedAt ?? ''),
              repo: widget.repo,
              familyProfilesCubit: widget.familyProfilesCubit)));

  @override
  Widget build(BuildContext context) {
    final conversation = _conversation;
    // Without a chat of its own, the booking's real state is shown instead.
    if (_noChat && conversation == null) {
      return ConsultationStatusPage(
          appointment: widget.appointment,
          repo: widget.repo,
          familyProfilesCubit: widget.familyProfilesCubit,
          myUserId: widget.myUserId);
    }
    if (conversation == null) {
      return Scaffold(
          backgroundColor: PatientTokens.bg,
          appBar: AppBar(
              title: Text(widget.appointment.doctorDisplayName,
                  maxLines: 1, overflow: TextOverflow.ellipsis)),
          body: _error != null
              ? ErrorPanel(_error!, onRetry: () {
                  setState(() => _error = null);
                  unawaited(_load());
                })
              : const Padding(
                  padding: EdgeInsets.all(16),
                  child: Column(children: [
                    SkeletonBlock(height: 64),
                    SizedBox(height: 12),
                    SkeletonBlock(height: 64),
                  ])));
    }
    final opensAt = _opensAt;
    return PatientChatPage(
        conversation: conversation,
        doctorDisplayName: widget.appointment.doctorDisplayName,
        repo: _chats,
        myUserId: widget.myUserId,
        lock: opensAt == null
            ? null
            : ChatLock(
                opensAt: opensAt,
                startsAt: _booking.startTime,
                left: () => _booking.untilChatOpens(saved: _answer == null),
                onUpload: _upload),
        onSummary: _booking.status == 'COMPLETED' ? _summary : null);
  }
}
