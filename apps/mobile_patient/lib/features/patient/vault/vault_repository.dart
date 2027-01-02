// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import '../../../core/cache/offline_documents.dart';
import '../../../core/cache/patient_cache_store.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/client_error_reporter.dart';
import '../../../core/network/connectivity_service.dart';
import '../../../core/time/server_clock.dart';
import 'vault_models.dart';

/// Backs `GET /patients/me/documents` (plan's gap #2, M7 Health Vault) and
/// resolving a real, short-lived download URL for one document via the
/// pre-existing `GET /appointments/:id/documents/:document_id`.
class VaultRepository {
  VaultRepository(this.api,
      {this.cache, this.connectivity, OfflineDocumentStore? offline})
      : _offline = offline;
  final ApiClient api;
  final PatientCacheStore? cache;
  final ConnectivityService? connectivity;
  final OfflineDocumentStore? _offline;

  /// Encrypted on-device copies for offline Health Records; the app-wide
  /// store unless a test injects one.
  OfflineDocumentStore? get offline => _offline ?? OfflineDocuments.store;

  /// At most this many documents are downloaded in the background per load.
  static const prefetchLimit = 40;

  /// The most the server gives at once, and where the list ends at last.
  static const pageSize = 100, listLimit = 1000;

  bool get isOffline => connectivity?.isOffline == true;

  void requireOnline() {
    if (isOffline) {
      throw const ApiException(
          null, 'Internet connection is required for this action.',
          clientKind: 'NEEDS_INTERNET');
    }
  }

  dynamic _data(dynamic r) {
    final body = r.data;
    if (body is Map && body.containsKey('data')) return body['data'];
    return body;
  }

  List<dynamic> _listData(dynamic value) {
    if (value is List) return value;
    throw const FormatException('Unexpected response shape.');
  }

  /// [profileId]: `null` lists the caller's own self profile's documents; a
  /// dependent's id scopes to that dependent instead (§5b). Only the
  /// self-profile result is cached, matching every other profile-scoped
  /// repository in this app — a dependent's cached documents could otherwise
  /// leak into view while offline under the wrong active profile.
  Future<List<PatientDocumentDto>> documents({String? profileId}) async {
    try {
      requireOnline();
      // All of them: the server gives 50 when not asked for more, and the
      // list then just ended there (edge cases 2027-01-01, EC-29). A file
      // added meanwhile moves the rest down by one, hence the ids.
      final raw = <dynamic>[];
      final seen = <String>{};
      for (var offset = 0; offset < listLimit; offset += pageSize) {
        final page =
            _listData(_data(await api.get('/patients/me/documents', query: {
          if (profileId != null) 'profile_id': profileId,
          'limit': '$pageSize',
          'offset': '$offset',
        })));
        raw.addAll(page.where((e) => seen.add('${(e as Map)['id']}')));
        if (page.length < pageSize) break;
      }
      final parsed = raw
          .map((e) =>
              PatientDocumentDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (profileId == null) {
        await cache?.write('documents', raw, ttl: const Duration(minutes: 15));
      }
      // Copies opened while offline.
      unawaited(_reportOpened());
      return parsed;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'HealthVault', operation: 'load');
      rethrow;
    }
  }

  Future<List<PatientDocumentDto>> cachedDocuments() async {
    final saved = await cache?.read('documents');
    if (saved?.data is List) {
      try {
        return (saved!.data as List)
            .map((e) => PatientDocumentDto.fromJson(
                Map<String, dynamic>.from(e as Map)))
            .toList();
      } catch (_) {}
    }
    return const [];
  }

  /// Resolves an absolute, openable URL for one document — the response's
  /// `download_url` is a server-relative path
  /// (`/api/v1/documents/download?token=...`) backed by a one-time,
  /// short-lived Redis grant (`prescription_handlers::get_document_download_url`),
  /// not a client-supplied id, so this must be re-resolved every time a
  /// document is opened rather than cached.
  ///
  /// [offlineCopy]: only to keep on the phone, nobody is looking at it. The
  /// server records every other download as the patient having seen the
  /// document, and that is evidence in a complaint (edge cases 2027-01-01,
  /// EC-28).
  Future<Uri> resolveDownloadUrl(String appointmentId, String documentId,
      {bool offlineCopy = false}) async {
    try {
      requireOnline();
      final raw = _data(await api.get(
          '/appointments/$appointmentId/documents/$documentId',
          query: {if (offlineCopy) 'offline_copy': 'true'}));
      final path =
          Map<String, dynamic>.from(raw as Map)['download_url'] as String;
      return api.resolveServerUrl(path);
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'HealthVault', operation: 'resolve_download_url');
      rethrow;
    }
  }

  /// Remediation E2: mints a fresh, single-use document-download grant via
  /// [resolveDownloadUrl] and immediately redeems it for the actual bytes,
  /// in-memory — never via `launchUrl`/an external application. The grant is
  /// one-time (server-side `GETDEL`), so this must be called again for every
  /// retry rather than reusing a previously-resolved URL.
  ///
  /// Offline Health Records: every fetched document is kept as an encrypted
  /// copy ([OfflineDocumentStore]), and a saved document opens from the phone,
  /// with or without a connection: a stored file never changes on the server
  /// (product owner, 2026-12-24: no download at every opening).
  Future<TypedBytes> fetchDocumentBytes(
      String appointmentId, String documentId) async {
    final copy = await offline?.get(documentId);
    if (copy != null) {
      unawaited(_reportOpened(
          {'appointment': appointmentId, 'document': documentId}));
      return copy;
    }
    return _download(appointmentId, documentId);
  }

  Future<void> _reports = Future.value();

  /// Tells the server that a copy kept on the phone was [opened]: it sees no
  /// download for it. Kept on the phone until the server has heard it, so an
  /// opening without a connection is told later, with its own time.
  Future<void> _reportOpened([Map<String, String>? opened]) =>
      _reports = _reports.then((_) async {
        final kept = (await cache?.read('documents_opened'))?.data;
        final waiting = [
          if (kept is List)
            for (final e in kept) Map<String, String>.from(e as Map),
          if (opened != null)
            {...opened, 'opened_at': ServerClock.now().toIso8601String()},
        ];
        if (waiting.isEmpty) return;
        // Enough for an evidence trail; it never grows without an end.
        if (waiting.length > 50) waiting.removeRange(0, waiting.length - 50);
        if (opened != null) await cache?.write('documents_opened', waiting);
        while (waiting.isNotEmpty && !isOffline) {
          final next = waiting.first;
          try {
            await api.post(
                '/appointments/${next['appointment']}/documents/${next['document']}/viewed',
                data: {'opened_at': next['opened_at']});
          } on ApiException catch (e) {
            // Not heard: again with the next opening or list. A refusal (the
            // document is gone, an older server) stays one.
            if (e.outcomeUnknown) break;
          }
          waiting.removeAt(0);
          await cache?.write('documents_opened', waiting);
        }
      }).catchError((_) {});

  Future<TypedBytes> _download(String appointmentId, String documentId,
      {bool offlineCopy = false}) async {
    if (isOffline) {
      throw const ApiException(null,
          'This document is not saved on this phone yet. Open it once while online.');
    }
    try {
      final url = await resolveDownloadUrl(appointmentId, documentId,
          offlineCopy: offlineCopy);
      final result = await api.getBytesWithType(url.toString());
      try {
        await offline?.put(documentId, result);
      } catch (_) {/* saving for offline is best-effort */}
      return result;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'HealthVault', operation: 'fetch_document_bytes');
      rethrow;
    }
  }

  /// Ids of the documents saved on this phone.
  Future<Set<String>> savedDocumentIds() async {
    try {
      return await offline?.savedIds() ?? <String>{};
    } catch (_) {
      return <String>{};
    }
  }

  /// Downloads documents not yet saved on this phone, newest first, one at a
  /// time, so the Health Vault opens offline later. Stops when the phone goes
  /// offline; a document that fails is simply retried on the next load.
  Future<Set<String>> saveForOffline(List<PatientDocumentDto> documents) async {
    final saved = await savedDocumentIds();
    final store = offline;
    if (store == null) return saved;
    final newestFirst = [...documents]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    var fetched = 0;
    for (final doc in newestFirst) {
      if (fetched >= prefetchLimit || isOffline) break;
      if (saved.contains(doc.id)) continue;
      // The space is used up: an older document would push out a newer one,
      // and both would be downloaded again at every visit.
      if (await store.isFull) break;
      fetched++;
      try {
        await _download(doc.appointmentId, doc.id, offlineCopy: true);
        saved.add(doc.id);
      } catch (_) {}
    }
    return saved;
  }
}
