// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/widgets/appear.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/l10n/kenya_time.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/keep_fresh.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../l10n/app_localizations.dart';
import '../booking/booking_repository.dart';
import '../home/home_models.dart';
import '../profile/family_profiles_cubit.dart';
import 'appointment_destination.dart';

/// The patient's consultations, both modalities: current (booked, waiting,
/// in progress) and past (completed, cancelled, expired). Each entry opens
/// through [openAppointment], so it always reflects the latest server state.
/// Only what the server returns is shown; no clinical summary is invented.
class ConsultationHistoryPage extends StatefulWidget {
  const ConsultationHistoryPage(
      {super.key,
      required this.repo,
      required this.familyProfilesCubit,
      this.myUserId});
  final BookingRepository repo;
  final FamilyProfilesCubit familyProfilesCubit;
  final String? myUserId;

  @override
  State<ConsultationHistoryPage> createState() =>
      _ConsultationHistoryPageState();
}

class _ConsultationHistoryPageState extends State<ConsultationHistoryPage> {
  bool _past = false;
  bool _loading = true;
  String? _error;
  List<AppointmentSummaryDto> _items = const [];

  /// The last page was full, so older consultations may follow.
  bool _hasMore = false;
  bool _loadingMore = false;

  /// Bumped by every load: an answer for a tab that is no longer shown is
  /// dropped (bug audit F19: a slow Current load could replace Past).
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _showSaved();
    _load();
  }

  /// The chosen tab as last seen, until its new answer comes in.
  void _showSaved() {
    final saved = widget.repo.savedAppointments(_past ? 'past' : 'upcoming',
        profileId: widget.familyProfilesCubit.state.activeProfileId);
    _items = saved ?? const [];
    _hasMore = false;
    _loading = saved == null;
  }

  Future<List<AppointmentSummaryDto>> _fetch({int offset = 0}) =>
      widget.repo.myAppointments(_past ? 'past' : 'upcoming',
          profileId: widget.familyProfilesCubit.state.activeProfileId,
          offset: offset);

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loadingMore = false;
      _error = null;
    });
    try {
      final items = await _fetch();
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = items;
        _hasMore = items.length >= BookingRepository.historyPageSize;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = e is ApiException
            ? e.userMessage
            : AppLocalizations.of(context).consultStatusLoadError;
      });
    }
  }

  /// Brings the open list up to date; a failure leaves it as it is.
  Future<void> _refresh() async {
    if (_loading || _loadingMore) return;
    if (_error != null) return _load();
    final generation = _generation;
    try {
      final fresh = <AppointmentSummaryDto>[];
      bool more;
      do {
        final page = await _fetch(offset: fresh.length);
        fresh.addAll(page);
        more = page.length >= BookingRepository.historyPageSize;
      } while (more && fresh.length < _items.length);
      if (!mounted || generation != _generation || _loadingMore) return;
      setState(() {
        _items = fresh;
        _hasMore = more;
      });
    } catch (_) {/* the next time */}
  }

  /// The next page of history (it was capped at the first 100).
  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    final generation = _generation;
    setState(() => _loadingMore = true);
    try {
      final more = await _fetch(offset: _items.length);
      if (!mounted || generation != _generation) return;
      setState(() {
        final byId = {
          for (final a in [..._items, ...more]) a.id: a
        };
        _items = byId.values.toList();
        _hasMore = more.length >= BookingRepository.historyPageSize;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e is ApiException
              ? e.userMessage
              : AppLocalizations.of(context).consultStatusLoadError)));
    }
  }

  Future<void> _open(AppointmentSummaryDto a) async {
    try {
      await openAppointment(context,
          appointmentId: a.id,
          repo: widget.repo,
          familyProfilesCubit: widget.familyProfilesCubit,
          myUserId: widget.myUserId);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e is ApiException
              ? e.userMessage
              : AppLocalizations.of(context).consultStatusLoadError)));
    }
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      body: SafeArea(
        child: Column(children: [
          PatientPageHeader(l.historyTitle, l.historySubtitle,
              onRefresh: _load),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
            child: Row(children: [
              Expanded(child: _tab(l.historyCurrent, !_past, false)),
              const SizedBox(width: 10),
              Expanded(child: _tab(l.historyPast, _past, true)),
            ]),
          ),
          Expanded(
            child: KeepFresh(
                refresh: _refresh,
                connectivity: widget.repo.connectivity,
                child: RefreshIndicator(
                  onRefresh: _load,
                  child: _loading
                      ? ListView(
                          padding: const EdgeInsets.all(18),
                          children: const [
                              SkeletonBlock(height: 84),
                              SizedBox(height: 10),
                              SkeletonBlock(height: 84),
                            ])
                      : _error != null && _items.isEmpty
                          ? ListView(
                              padding: const EdgeInsets.all(18),
                              children: [InlineError(_error!, onRetry: _load)])
                          : _items.isEmpty
                              ? ListView(
                                  padding: const EdgeInsets.all(24),
                                  children: [
                                      Text(
                                          _past
                                              ? l.historyEmptyPast
                                              : l.historyEmptyCurrent,
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                              color: PatientTokens.textSub)),
                                    ])
                              : ListView.separated(
                                  padding:
                                      const EdgeInsets.fromLTRB(18, 4, 18, 24),
                                  itemCount: _items.length +
                                      (_hasMore || _error != null ? 1 : 0),
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 10),
                                  itemBuilder: (context, i) => i ==
                                              _items.length &&
                                          _error != null
                                      // The list is the last one that loaded.
                                      ? InlineError(_error!, onRetry: _load)
                                      : i < _items.length
                                          ? Appear(
                                              index: i,
                                              child: _HistoryCard(
                                                  item: _items[i],
                                                  onTap: _open))
                                          : Center(
                                              child: OutlinedButton(
                                                  key: const ValueKey(
                                                      'history-load-more'),
                                                  onPressed: _loadingMore
                                                      ? null
                                                      : _loadMore,
                                                  child:
                                                      Text(l.blogsLoadMore))),
                                ),
                )),
          ),
        ]),
      ),
    );
  }

  Widget _tab(String label, bool selected, bool past) => SizedBox(
        height: 44,
        child: selected
            ? FilledButton(onPressed: () {}, child: Text(label))
            : OutlinedButton(
                onPressed: () {
                  setState(() {
                    _past = past;
                    _showSaved();
                  });
                  _load();
                },
                child: Text(label)),
      );
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({required this.item, required this.onTap});
  final AppointmentSummaryDto item;
  final ValueChanged<AppointmentSummaryDto> onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final video = item.modality == 'VIDEO';
    final locale = Localizations.localeOf(context).toLanguageTag();
    final outcome = historyOutcomeLabel(l, item.clinicalOutcome);
    return PatientCard(
      child: InkWell(
        onTap: () => onTap(item),
        child: Row(children: [
          Icon(video ? Icons.videocam_rounded : Icons.chat_bubble_rounded,
              color: PatientTokens.primaryDark),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item.doctorDisplayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, color: PatientTokens.navy)),
              const SizedBox(height: 2),
              Text(
                  '${video ? l.consultVideo : l.consultChat} • '
                  '${DateFormat('EEE, d MMM y', locale).format(kenyaTime(item.startTime))} '
                  '${formatTimeEat(item.startTime)}',
                  style: const TextStyle(
                      fontSize: 12.5, color: PatientTokens.textSub)),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 4, children: [
                StatusChip(historyStatusLabel(l, item.status,
                    lapsed: item.lapsed, missed: item.missed)),
                if (outcome != null)
                  Text(outcome,
                      style: const TextStyle(
                          fontSize: 12, color: PatientTokens.ink)),
              ]),
            ]),
          ),
          const Icon(Icons.chevron_right_rounded),
        ]),
      ),
    );
  }
}

String historyStatusLabel(AppLocalizations l, String status,
        {bool lapsed = false, bool missed = false}) =>
    switch (status) {
      _ when missed => l.apptStatusMissed,
      _ when lapsed => l.apptStatusLapsed,
      'CONFIRMED' => l.apptStatusConfirmed,
      'WAITING' => l.apptStatusWaiting,
      'IN_CONSULTATION' => l.apptStatusInConsultation,
      'COMPLETED' => l.apptStatusCompleted,
      'CANCELLED' => l.apptStatusCancelled,
      'EXPIRED' => l.apptStatusExpired,
      _ => l.historyStatusClosed,
    };

String? historyOutcomeLabel(AppLocalizations l, String? outcome) =>
    switch (outcome) {
      'COMPLETED_WITH_RX' => l.historyOutcomeWithRx,
      'COMPLETED_NO_RX' => l.historyOutcomeNoRx,
      'REFERRED' => l.historyOutcomeReferred,
      'ESCALATED' => l.historyOutcomeEscalated,
      _ => null,
    };
