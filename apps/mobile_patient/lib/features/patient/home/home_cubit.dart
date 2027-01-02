// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/l10n/app_words.dart';
import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/connectivity_service.dart';
import '../reminders/reminder_models.dart';
import '../reminders/reminder_services.dart';
import 'home_models.dart';
import 'home_tips.dart';
import 'home_repository.dart';

const _unset = Object();

class HomeState {
  const HomeState({
    this.loading = false,
    this.refreshing = false,
    this.offline = false,
    this.error,
    this.upcoming = const [],
    this.lastUpdatedAt,
    this.fromCache = false,
    this.everBooked,
    this.todayReminder,
    this.todayReminderAt,
    this.tipTurn,
  });
  final bool loading, refreshing, offline;
  final String? error;
  final List<AppointmentSummaryDto> upcoming;
  final DateTime? lastUpdatedAt;

  /// [upcoming] came from the on-device cache, not from the server just now.
  final bool fromCache;

  /// Whether the active profile has ever booked (upcoming or past); `null`
  /// until the server has said.
  final bool? everBooked;

  /// The reminder that rings next later today on this device, and when.
  final Reminder? todayReminder;
  final DateTime? todayReminderAt;

  /// Whose turn it is on the friendly card; null when there is none to show
  /// (not read yet, or put away for this visit).
  final int? tipTurn;

  /// The friendly card. Waits for the server's answer, so it never suggests
  /// booking to someone who has a consultation coming up.
  HomeTip? get tip {
    final turn = tipTurn;
    if (turn == null || offline || fromCache || lastUpdatedAt == null) {
      return null;
    }
    return HomeTip.forTurn(turn,
        neverBooked: everBooked == false, hasUpcoming: nextUpcoming != null);
  }

  /// The single nearest upcoming confirmed/pending consultation, if any —
  /// shown on the Book Consultation landing.
  AppointmentSummaryDto? get nextUpcoming =>
      upcoming.where((a) => !a.lapsed).firstOrNull;

  /// The consultation the Home card shows (product decision 2026-11-13,
  /// CLAUDE.md rule 2.4): visible only inside the server's window, which opens
  /// 15 minutes before the start, for both video and chat. Decided from the
  /// server's own `join` instants and clock (never the device clock alone) and
  /// only from fresh server data, never from the cache.
  AppointmentSummaryDto? homeCardAppointment([DateTime? now]) {
    if (fromCache) return null;
    for (final a in upcoming) {
      if (a.lapsed) continue;
      if (!const ['CONFIRMED', 'WAITING', 'IN_CONSULTATION']
          .contains(a.status)) {
        continue;
      }
      if (a.status == 'IN_CONSULTATION') return a;
      final join = a.join;
      if (join != null && join.withinWindow(now)) return a;
    }
    return null;
  }

  HomeState copyWith({
    bool? loading,
    bool? refreshing,
    bool? offline,
    Object? error = _unset,
    List<AppointmentSummaryDto>? upcoming,
    DateTime? lastUpdatedAt,
    bool? fromCache,
    Object? everBooked = _unset,
    Object? todayReminder = _unset,
    Object? todayReminderAt = _unset,
    Object? tipTurn = _unset,
  }) =>
      HomeState(
        everBooked: identical(everBooked, _unset)
            ? this.everBooked
            : everBooked as bool?,
        todayReminder: identical(todayReminder, _unset)
            ? this.todayReminder
            : todayReminder as Reminder?,
        todayReminderAt: identical(todayReminderAt, _unset)
            ? this.todayReminderAt
            : todayReminderAt as DateTime?,
        tipTurn: identical(tipTurn, _unset) ? this.tipTurn : tipTurn as int?,
        fromCache: fromCache ?? this.fromCache,
        loading: loading ?? this.loading,
        refreshing: refreshing ?? this.refreshing,
        offline: offline ?? this.offline,
        error: identical(error, _unset) ? this.error : error as String?,
        upcoming: upcoming ?? this.upcoming,
        lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
      );
}

class HomeCubit extends Cubit<HomeState> {
  HomeCubit(this.repo,
      {this.connectivity, this.reminders, this.tips, DateTime Function()? now})
      : _now = now ?? DateTime.now,
        super(const HomeState()) {
    _connectivitySubscription = connectivity?.changes.listen((status) {
      if (status == NetworkStatus.offline) {
        emit(state.copyWith(offline: true));
      } else if (status == NetworkStatus.online && state.offline) {
        load();
      }
    });
  }
  final HomeRepository repo;
  final ConnectivityService? connectivity;

  /// The device's reminders, for the "next step" card (none in tests that
  /// do not pass one).
  final ReminderStore? reminders;

  /// Whose turn it is on the friendly card (none in tests that do not pass
  /// one).
  final HomeTipTurns? tips;
  final DateTime Function() _now;
  String? _reminderUser;
  StreamSubscription<NetworkStatus>? _connectivitySubscription;
  bool _refreshInFlight = false;
  // `null` = the caller's own self profile. Set via [setActiveProfile], kept
  // across calls to [load] (e.g. pull-to-refresh) so a refresh doesn't
  // silently snap back to "self" while a dependent is active.
  String? _activeProfileId;

  /// The profile whose server answer is on screen, or null while there is
  /// none. A refresh keeps it: falling back to the saved copy took the "next
  /// step" card away and brought it back at every refresh, so the whole page
  /// jumped (2026-12-24).
  (String?,)? _live;

  /// The profile the server has answered for, or failed to, since it was
  /// chosen.
  (String?,)? _asked;
  bool _tipPutAway = false;

  /// The first answer is still on its way, and with it a card for almost
  /// everyone. Home keeps its place meanwhile: coming in late, the card pushed
  /// the whole page down just as someone went to tap it.
  bool get awaitingStep =>
      tips != null && !_tipPutAway && _asked != (_activeProfileId,);

  /// Re-queries this Home card for a different profile (§5b — the Family
  /// Profiles switcher). A no-op if the id hasn't actually changed, so a
  /// rebuild that just re-reads the same active profile doesn't trigger a
  /// redundant network call.
  void setActiveProfile(String? profileId) {
    if (profileId == _activeProfileId) return;
    _activeProfileId = profileId;
    // Nothing of the other profile stays, also while a load still runs.
    _live = null;
    _asked = null;
    emit(state.copyWith(everBooked: null, upcoming: const [], fromCache: true));
    load();
  }

  /// Reminders are stored per account: reads the signed-in account's.
  void setReminderUser(String? userId) {
    if (userId == _reminderUser) return;
    _reminderUser = userId;
    mayAskCounty = false;
    unawaited(loadReminders());
    unawaited(_loadTip(userId));
  }

  /// This cubit lives for one signed-in visit, so each visit gets one card.
  Future<void> _loadTip(String? userId) async {
    final turns = tips;
    if (turns == null || userId == null || userId.isEmpty) return;
    final turn = await turns.read(userId);
    final putAway = await turns.countyPutAway(userId);
    if (isClosed || userId != _reminderUser) return;
    mayAskCounty = !putAway;
    emit(state.copyWith(tipTurn: turn));
  }

  /// The card reached the screen: the next visit gets the other one.
  void tipShown() {
    if (awaitingStep) return; // only its place is there yet
    final turn = state.tipTurn, user = _reminderUser;
    if (turn != null && user != null) unawaited(tips?.shown(user, turn));
  }

  /// Opened or put away: gone until the next visit.
  void tipDone() {
    _tipPutAway = true;
    emit(state.copyWith(tipTurn: null));
  }

  /// False until it is known that this account has not put the question away.
  bool mayAskCounty = false;

  void putCountyAway() {
    final user = _reminderUser;
    mayAskCounty = false;
    if (user != null) unawaited(tips?.putCountyAway(user));
    emit(state.copyWith());
  }

  /// Finds the reminder that rings next later today (device time).
  Future<void> loadReminders() async {
    final store = reminders;
    final user = _reminderUser;
    if (store == null || user == null || user.isEmpty) return;
    List<Reminder> items;
    try {
      items = await store.load(user);
    } catch (_) {
      return;
    }
    if (isClosed) return;
    final now = _now();
    Reminder? next;
    DateTime? nextAt;
    for (final r in items) {
      if (!r.enabled) continue;
      final at = r.nextAlert(now);
      if (at == null ||
          at.year != now.year ||
          at.month != now.month ||
          at.day != now.day) {
        continue;
      }
      if (nextAt == null || at.isBefore(nextAt)) {
        next = r;
        nextAt = at;
      }
    }
    emit(state.copyWith(todayReminder: next, todayReminderAt: nextAt));
  }

  Future<void> load() async {
    if (_refreshInFlight) return;
    _refreshInFlight = true;
    unawaited(loadReminders());
    // The profile this load is for. A switch while it runs drops its results
    // and loads the new profile when it ends (bug audit F4: Home showed the
    // previous profile's consultation).
    final profile = _activeProfileId;
    bool stale() => profile != _activeProfileId;
    final viewingSelf = profile == null;
    final List<AppointmentSummaryDto> cached = viewingSelf
        ? await repo.cachedUpcomingAppointments()
        : const <AppointmentSummaryDto>[];
    if (isClosed) return;
    if (stale()) {
      _refreshInFlight = false;
      return load();
    }
    if (_live == (profile,)) {
      emit(state.copyWith(refreshing: true, offline: false, error: null));
    } else if (cached.isNotEmpty) {
      emit(state.copyWith(
          loading: false,
          refreshing: true,
          offline: false,
          error: null,
          upcoming: cached,
          fromCache: true));
    } else {
      emit(state.copyWith(
          loading: true,
          refreshing: false,
          offline: false,
          error: null,
          upcoming: const []));
    }
    try {
      final upcoming = await repo.upcomingAppointments(profileId: profile);
      if (isClosed || stale()) return;
      // Asked once per profile, and only while nothing is upcoming.
      bool? everBooked =
          upcoming.isNotEmpty || state.everBooked == true ? true : null;
      if (everBooked == null) {
        try {
          everBooked = await repo.hasPastAppointments(profileId: profile);
        } catch (_) {
          // Unknown: the first-booking card stays hidden.
        }
        if (isClosed || stale()) return;
      }
      _live = _asked = (profile,);
      emit(state.copyWith(
        loading: false,
        refreshing: false,
        offline: false,
        error: null,
        upcoming: upcoming,
        fromCache: false,
        lastUpdatedAt: DateTime.now().toUtc(),
        everBooked: everBooked,
      ));
    } catch (e) {
      if (isClosed || stale()) return;
      // Not known to be current any more: back to the saved copy, which the
      // Home card never shows.
      _live = null;
      _asked = (profile,);
      emit(state.copyWith(
        loading: false,
        refreshing: false,
        upcoming: cached,
        fromCache: cached.isNotEmpty || state.fromCache,
        offline: cached.isNotEmpty && e is ApiException && e.status == null,
        error: e is ApiException
            ? e.userMessage
            : say((t) => t.errHomeUpcomingLoad,
                'Unable to load your upcoming consultations.'),
      ));
    } finally {
      _refreshInFlight = false;
      if (!isClosed && stale()) unawaited(load());
    }
  }

  @override
  Future<void> close() {
    _connectivitySubscription?.cancel();
    return super.close();
  }
}
