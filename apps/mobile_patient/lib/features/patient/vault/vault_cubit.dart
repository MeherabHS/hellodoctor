// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/l10n/app_words.dart';
import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/connectivity_service.dart';
import 'vault_models.dart';
import 'vault_repository.dart';

const _unset = Object();

class VaultState {
  const VaultState({
    this.loading = false,
    this.refreshing = false,
    this.offline = false,
    this.error,
    this.documents = const [],
    this.lastUpdatedAt,
    this.savedIds = const {},
  });
  final bool loading, refreshing, offline;
  final String? error;
  final List<PatientDocumentDto> documents;
  final DateTime? lastUpdatedAt;

  /// Documents saved (encrypted) on this phone, openable offline.
  final Set<String> savedIds;

  VaultState copyWith({
    bool? loading,
    bool? refreshing,
    bool? offline,
    Object? error = _unset,
    List<PatientDocumentDto>? documents,
    DateTime? lastUpdatedAt,
    Set<String>? savedIds,
  }) =>
      VaultState(
        loading: loading ?? this.loading,
        refreshing: refreshing ?? this.refreshing,
        offline: offline ?? this.offline,
        error: identical(error, _unset) ? this.error : error as String?,
        documents: documents ?? this.documents,
        lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
        savedIds: savedIds ?? this.savedIds,
      );
}

/// Owns the Health Vault list (plan's gap #2, M7). Mirrors `HomeCubit`'s
/// active-profile pattern exactly (§5b requires M7 to scope reads to the
/// currently active profile, not always "the account") — `null` = the
/// caller's own self profile.
class VaultCubit extends Cubit<VaultState> {
  VaultCubit(this.repo, {this.connectivity}) : super(const VaultState()) {
    _connectivitySubscription = connectivity?.changes.listen((status) {
      if (status == NetworkStatus.offline) {
        emit(state.copyWith(offline: true));
      } else if (status == NetworkStatus.online && state.offline) {
        load();
      }
    });
  }
  final VaultRepository repo;
  final ConnectivityService? connectivity;
  StreamSubscription<NetworkStatus>? _connectivitySubscription;
  bool _refreshInFlight = false;
  String? _activeProfileId;

  /// The profile whose server list is on screen, or null while there is none.
  /// A refresh keeps it; a family member's list has no saved copy, so it used
  /// to vanish behind the loading rows every time (2026-12-24).
  (String?,)? _live;

  /// Re-queries the vault for a different profile (§5b). A no-op if the id
  /// hasn't actually changed.
  void setActiveProfile(String? profileId) {
    if (profileId == _activeProfileId) return;
    _activeProfileId = profileId;
    // Nobody sees another person's documents, also while a load still runs.
    _live = null;
    emit(state.copyWith(loading: true, documents: const []));
    load();
  }

  /// [quiet]: brings the list on screen up to date; a failure leaves it.
  Future<void> load({bool quiet = false}) async {
    if (_refreshInFlight) return;
    _refreshInFlight = true;
    // As on Home: a switch while this runs drops its results and loads the
    // new profile when it ends.
    final profile = _activeProfileId;
    bool stale() => profile != _activeProfileId;
    final viewingSelf = profile == null;
    final cached = viewingSelf
        ? await repo.cachedDocuments()
        : const <PatientDocumentDto>[];
    final saved = await repo.savedDocumentIds();
    if (isClosed) return;
    if (stale()) {
      _refreshInFlight = false;
      return load();
    }
    emit(state.copyWith(savedIds: saved));
    if (_live != (profile,) || state.error != null) quiet = false;
    if (quiet) {
      // Nothing on the page says that it is being asked again.
    } else if (_live == (profile,)) {
      emit(state.copyWith(refreshing: true, offline: false, error: null));
    } else if (cached.isNotEmpty) {
      emit(state.copyWith(
          loading: false,
          refreshing: true,
          offline: false,
          error: null,
          documents: cached));
    } else {
      emit(state.copyWith(
          loading: true,
          refreshing: false,
          offline: false,
          error: null,
          documents: const []));
    }
    try {
      final documents = await repo.documents(profileId: profile);
      if (isClosed || stale()) return;
      _live = (profile,);
      emit(state.copyWith(
        loading: false,
        refreshing: false,
        offline: false,
        error: null,
        documents: documents,
        lastUpdatedAt: DateTime.now().toUtc(),
      ));
      unawaited(_saveForOffline(documents));
    } catch (e) {
      if (isClosed || stale() || quiet) return;
      _live = null;
      emit(state.copyWith(
        loading: false,
        refreshing: false,
        documents: cached,
        offline: cached.isNotEmpty && e is ApiException && e.status == null,
        error: e is ApiException
            ? e.userMessage
            : say((t) => t.errVaultLoad, 'Unable to load your Health Vault.'),
      ));
    } finally {
      _refreshInFlight = false;
      if (!isClosed && stale()) unawaited(load());
    }
  }

  /// Health Records offline: downloads what is not yet saved on this phone,
  /// in the background, after the list has shown.
  Future<void> _saveForOffline(List<PatientDocumentDto> documents) async {
    final saved = await repo.saveForOffline(documents);
    if (!isClosed) emit(state.copyWith(savedIds: saved));
  }

  @override
  Future<void> close() {
    _connectivitySubscription?.cancel();
    return super.close();
  }
}
