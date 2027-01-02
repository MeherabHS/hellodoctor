// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// ignore_for_file: prefer_const_constructors, prefer_const_literals_to_create_immutables, use_build_context_synchronously
import '../../../core/widgets/appear.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import '../../../core/l10n/kenya_time.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/keep_fresh.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/black_app_bar.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../l10n/app_localizations.dart';
import '../profile/family_profiles_cubit.dart';
import 'clinical_pdf_viewer.dart';
import 'vault_cubit.dart';
import 'vault_models.dart';
import 'vault_repository.dart';

/// `docs/design/prototype/index.html` view-5 — "Health Vault". Tabs are relabeled from
/// the prototype's "All Records / e-Prescriptions / Lab Reports / Doctor
/// Notes" to "All / e-Prescriptions / My Uploads": the backend has exactly
/// two document kinds (`PRESCRIPTION`, doctor-issued; `INTAKE`,
/// patient-uploaded) — it does not distinguish a lab report from a doctor's
/// note within an intake upload, so inventing that split client-side would
/// be a fabricated category, not a real filter.
class HealthVaultPage extends StatefulWidget {
  const HealthVaultPage({
    super.key,
    required this.repo,
    required this.familyProfilesCubit,
    this.initialKind = 'all',
  });

  /// Initial tab: `all`, `PRESCRIPTION` or `INTAKE`.
  final String initialKind;
  final VaultRepository repo;
  final FamilyProfilesCubit familyProfilesCubit;

  @override
  State<HealthVaultPage> createState() => _HealthVaultPageState();
}

class _HealthVaultPageState extends State<HealthVaultPage> {
  late final VaultCubit _cubit;
  late String _kindFilter = widget.initialKind;
  final Set<String> _openingIds = {};

  @override
  void initState() {
    super.initState();
    _cubit = VaultCubit(widget.repo, connectivity: widget.repo.connectivity)
      ..setActiveProfile(widget.familyProfilesCubit.state.activeProfileId)
      ..load();
  }

  @override
  void dispose() {
    _cubit.close();
    super.dispose();
  }

  /// Remediation E2: fetches the document's bytes and cross-checks the
  /// server's own authoritative `Content-Type` response header against the
  /// `mimeType` declared in the document listing. A mismatch means the
  /// listing and the actual stored object disagree about what this file is —
  /// refuse to render either way rather than trusting either source alone.
  Future<Uint8List> _loadVerifiedBytes(PatientDocumentDto doc) async {
    final result =
        await widget.repo.fetchDocumentBytes(doc.appointmentId, doc.id);
    final declared = doc.mimeType;
    if (declared != null &&
        result.contentType != null &&
        declared.toLowerCase() != result.contentType) {
      throw const ApiException(
          409, 'This document could not be verified and was not opened.');
    }
    return result.bytes;
  }

  Future<void> _open(PatientDocumentDto doc) async {
    if (_openingIds.contains(doc.id)) return;
    if (widget.repo.isOffline && !_cubit.state.savedIds.contains(doc.id)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AppLocalizations.of(context).vaultNotSavedOffline)));
      return;
    }
    setState(() => _openingIds.add(doc.id));
    try {
      final mime = doc.mimeType?.toLowerCase();
      if (mime == 'image/jpeg' || mime == 'image/png') {
        // Bytes, not a URL: works offline from the saved copy and never
        // spends the one-time download grant on an image widget retry.
        final bytes = await _loadVerifiedBytes(doc);
        if (!mounted) return;
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) =>
              _ImageViewerPage(bytes: bytes, title: _titleOf(context, doc)),
        ));
      } else if (mime == 'application/pdf') {
        if (!mounted) return;
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ClinicalPdfViewer(
              load: () => _loadVerifiedBytes(doc),
              title: _titleOf(context, doc)),
        ));
      } else if (mounted) {
        // No external-application fallback for an unrecognized or missing
        // mime type — a safe "cannot preview" state, never a guess.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context).vaultOpenError)));
      }
    } catch (e) {
      if (!mounted) return;
      // The server's own reason (e.g. "The document file is unavailable; it
      // must be uploaded again.") instead of a generic message: a refused
      // request (4xx) is not a server error, so it never reaches the Admin
      // System Errors page and the text shown here is the only clue.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e is ApiException && e.status != null
              ? '${AppLocalizations.of(context).vaultOpenNowError} '
                  '(${e.status}: ${e.userMessage})'
              : AppLocalizations.of(context).vaultOpenNowError)));
      return;
    } finally {
      if (mounted) setState(() => _openingIds.remove(doc.id));
    }
  }

  String _titleOf(BuildContext context, PatientDocumentDto doc) => doc
          .isPrescription
      ? AppLocalizations.of(context).vaultPrescriptionTitle(doc.rxNumber ?? '')
      : AppLocalizations.of(context).vaultUploadedDocument;

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _cubit,
      child: Scaffold(
        backgroundColor: PatientTokens.bg,
        body: SafeArea(
          child: Column(children: [
            PatientPageHeader(AppLocalizations.of(context).vaultTitle,
                AppLocalizations.of(context).vaultSubtitle),
            BlocListener<FamilyProfilesCubit, FamilyProfilesState>(
              bloc: widget.familyProfilesCubit,
              listenWhen: (previous, current) =>
                  previous.activeProfileId != current.activeProfileId,
              listener: (context, state) =>
                  _cubit.setActiveProfile(state.activeProfileId),
              child: const SizedBox.shrink(),
            ),
            _KindTabs(
              selected: _kindFilter,
              onSelected: (k) => setState(() => _kindFilter = k),
            ),
            Expanded(
              child: BlocBuilder<VaultCubit, VaultState>(
                builder: (context, state) {
                  return KeepFresh(
                    refresh: () => _cubit.load(quiet: true),
                    connectivity: widget.repo.connectivity,
                    child: RefreshIndicator(
                      onRefresh: _cubit.load,
                      child: _VaultList(
                        state: state,
                        savedIds: state.savedIds,
                        kindFilter: _kindFilter,
                        openingIds: _openingIds,
                        onOpen: _open,
                        onRetry: _cubit.load,
                      ),
                    ),
                  );
                },
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _KindTabs extends StatelessWidget {
  const _KindTabs({required this.selected, required this.onSelected});
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tabs = [
      ('all', l10n.vaultAllRecords),
      ('PRESCRIPTION', l10n.vaultPrescriptions),
      ('INTAKE', l10n.vaultUploads),
    ];
    // Scrolls sideways: the three chips do not fit on a 360 dp phone.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Row(children: [
          for (final t in tabs)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(t.$2),
                selected: selected == t.$1,
                onSelected: (_) => onSelected(t.$1),
                selectedColor: PatientTokens.primaryLight,
                labelStyle: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: selected == t.$1
                        ? PatientTokens.primaryDark
                        : PatientTokens.text),
                side: const BorderSide(color: PatientTokens.border),
              ),
            ),
        ]),
      ),
    );
  }
}

class _VaultList extends StatelessWidget {
  const _VaultList({
    required this.state,
    required this.savedIds,
    required this.kindFilter,
    required this.openingIds,
    required this.onOpen,
    required this.onRetry,
  });
  final VaultState state;
  final VoidCallback onRetry;
  final Set<String> savedIds;
  final String kindFilter;
  final Set<String> openingIds;
  final void Function(PatientDocumentDto) onOpen;

  @override
  Widget build(BuildContext context) {
    if (state.loading && state.documents.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(18),
        children: const [
          SkeletonBlock(height: 70),
          SizedBox(height: 10),
          SkeletonBlock(height: 70),
        ],
      );
    }
    if (state.error != null && state.documents.isEmpty) {
      // A Retry button, and scrollable so pull-to-refresh works too (bug
      // audit F6: the error screen had no way out).
      return ListView(children: [
        Padding(
            padding: const EdgeInsets.only(top: 60),
            child: ErrorPanel(state.error!, onRetry: onRetry)),
      ]);
    }
    final visible = kindFilter == 'all'
        ? state.documents
        : state.documents.where((d) => d.kind == kindFilter).toList();
    if (visible.isEmpty) {
      return ListView(
        children: [
          Padding(
            padding: EdgeInsets.symmetric(vertical: 60),
            child: Column(children: [
              Icon(Icons.folder_off_outlined,
                  color: PatientTokens.textSub, size: 32),
              SizedBox(height: 8),
              Text(AppLocalizations.of(context).vaultEmpty,
                  style: TextStyle(
                      fontWeight: FontWeight.w700, color: PatientTokens.text)),
              SizedBox(height: 4),
              Text(AppLocalizations.of(context).vaultEmptyHint,
                  style: TextStyle(fontSize: 11, color: PatientTokens.textSub)),
            ]),
          ),
        ],
      );
    }

    // Grouped by consultation (product owner, 2026-11-13): each
    // consultation's documents together, newest consultation first, with
    // what the doctor sent kept apart from what the patient uploaded.
    final groups = <String, List<PatientDocumentDto>>{};
    for (final doc in visible) {
      groups.putIfAbsent(doc.appointmentId, () => []).add(doc);
    }
    DateTime when(List<PatientDocumentDto> docs) =>
        docs.first.consultationStart ?? docs.first.createdAt;
    final ordered = groups.values.toList()
      ..sort((a, b) => when(b).compareTo(when(a)));
    final l10n = AppLocalizations.of(context);

    Widget tile(PatientDocumentDto doc) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _DocumentTile(
            doc: doc,
            saved: savedIds.contains(doc.id),
            opening: openingIds.contains(doc.id),
            onTap: () => onOpen(doc),
          ),
        );

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
      children: appearAll([
        if (state.offline)
          const CacheStatusBar(offline: true, refreshing: false),
        for (final docs in ordered) ...[
          _ConsultationGroupHeader(doc: docs.first),
          if (docs.any((d) => d.isPrescription)) ...[
            _SectionLabel(l10n.vaultFromDoctor),
            for (final doc in docs.where((d) => d.isPrescription)) tile(doc),
          ],
          if (docs.any((d) => !d.isPrescription)) ...[
            _SectionLabel(l10n.vaultMyUploads),
            for (final doc in docs.where((d) => !d.isPrescription)) tile(doc),
          ],
          const SizedBox(height: 8),
        ],
      ]),
    );
  }
}

/// "Video consultation · Dr X · Fri, 13 Nov 2026 9:07 AM EAT · APT-…".
class _ConsultationGroupHeader extends StatelessWidget {
  const _ConsultationGroupHeader({required this.doc});
  final PatientDocumentDto doc;
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final start = doc.consultationStart;
    final type = doc.modality == 'CHAT' ? l10n.consultChat : l10n.consultVideo;
    final date = start == null
        ? null
        : '${DateFormat('EEE, d MMM y', l10n.localeName).format(kenyaTime(start))} '
            '${formatTimeEat(start)}';
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            [type, if (doc.doctorDisplayName != null) doc.doctorDisplayName]
                .join(' · '),
            style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                color: PatientTokens.navy)),
        if (date != null || doc.appointmentNumber != null)
          Text(
              [
                if (date != null) date,
                if (doc.appointmentNumber != null) doc.appointmentNumber
              ].join(' · '),
              style: const TextStyle(
                  fontSize: 11.5, color: PatientTokens.textSub)),
      ]),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 6),
        child: Text(text.toUpperCase(),
            style: const TextStyle(
                fontSize: 11,
                letterSpacing: 0.4,
                fontWeight: FontWeight.w800,
                color: PatientTokens.textSub)),
      );
}

class _DocumentTile extends StatelessWidget {
  const _DocumentTile(
      {required this.doc,
      required this.opening,
      required this.onTap,
      this.saved = false});
  final PatientDocumentDto doc;
  final bool opening;

  /// Saved (encrypted) on this phone: opens offline.
  final bool saved;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isRx = doc.isPrescription;
    return InkWell(
      onTap: opening ? null : onTap,
      borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
      child: PatientCard(
        child: Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
                color: isRx
                    ? PatientTokens.primaryLight
                    : PatientTokens.surfaceAlt,
                borderRadius: BorderRadius.circular(10)),
            alignment: Alignment.center,
            child: Icon(
                isRx ? Icons.medication_outlined : Icons.description_outlined,
                color:
                    isRx ? PatientTokens.primaryDark : PatientTokens.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  isRx
                      ? AppLocalizations.of(context)
                          .vaultPrescriptionTitle(doc.rxNumber ?? '')
                      : doc.pageNumber == null
                          ? AppLocalizations.of(context).vaultUploadedDocument
                          : AppLocalizations.of(context)
                              .vaultUploadedPage(doc.pageNumber.toString()),
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, color: PatientTokens.text)),
              Text(
                  isRx
                      ? '${doc.doctorDisplayName ?? ''} • ${doc.primarySpecialty ?? ''}'
                      : AppLocalizations.of(context).vaultUploadSource,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11.5, color: PatientTokens.textSub)),
              // The doctor's advice and correction notes, once per
              // prescription (on its first page).
              if (isRx && (doc.pageNumber ?? 1) == 1) ...[
                if (doc.advice case final advice?)
                  _DoctorWords(
                      AppLocalizations.of(context).vaultAdvice, advice),
                for (final c in doc.corrections)
                  _DoctorWords(
                      AppLocalizations.of(context).vaultDoctorNote(
                          c.createdAt == null
                              ? ''
                              : MaterialLocalizations.of(context)
                                  .formatShortDate(c.createdAt!)),
                      c.note),
              ],
              // Its line is kept free while a record is being saved: the list
              // must not move when that is done.
              Visibility(
                visible: saved,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.offline_pin_rounded,
                        size: 13, color: PatientTokens.primary),
                    const SizedBox(width: 4),
                    Text(AppLocalizations.of(context).vaultSavedOffline,
                        style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: PatientTokens.primary)),
                  ]),
                ),
              ),
            ]),
          ),
          if (opening)
            const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2))
          else
            StatusChip(
                isRx
                    ? AppLocalizations.of(context).vaultPrescriptionBadge
                    : AppLocalizations.of(context).vaultUploadBadge,
                color: isRx
                    ? PatientTokens.primaryLight
                    : PatientTokens.surfaceAlt,
                textColor:
                    isRx ? PatientTokens.primaryDark : PatientTokens.primary),
        ]),
      ),
    );
  }
}

/// Something the doctor wrote to the patient about a prescription.
class _DoctorWords extends StatelessWidget {
  const _DoctorWords(this.title, this.words);
  final String title, words;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 6, right: 8),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
            color: PatientTokens.primaryLight,
            borderRadius: BorderRadius.circular(8)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: PatientTokens.primaryDark)),
          const SizedBox(height: 2),
          Text(words,
              style:
                  const TextStyle(fontSize: 12.5, color: PatientTokens.text)),
        ]),
      );
}

class _ImageViewerPage extends StatelessWidget {
  const _ImageViewerPage({required this.bytes, required this.title});
  final Uint8List bytes;
  final String title;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: blackAppBar(title: title),
        body: Center(
          child: InteractiveViewer(
            // Small handwriting on a small phone.
            maxScale: 6,
            child: Image.memory(
              bytes,
              gaplessPlayback: true,
              errorBuilder: (context, error, stack) => Padding(
                padding: EdgeInsets.all(24),
                child: Text(AppLocalizations.of(context).vaultImageError,
                    style: TextStyle(color: Colors.white)),
              ),
            ),
          ),
        ),
      );
}
