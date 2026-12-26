// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import '../../../core/network/availability_refresh.dart';
// ignore_for_file: prefer_const_constructors, prefer_const_literals_to_create_immutables, use_build_context_synchronously

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/cache/patient_cache_store.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/connectivity_service.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../core/l10n/patient_labels.dart';
import '../../../l10n/app_localizations.dart';
import '../booking/booking_models.dart';
import '../booking/booking_repository.dart';
import '../booking/paid_chat_booking_modal.dart';
import '../booking/patient_booking_page.dart';
import '../profile/family_profiles_cubit.dart';
import 'directory_models.dart';
import 'directory_repository.dart';
import 'doctor_photo_avatar.dart';
import '../../../core/widgets/appear.dart';

/// `docs/design/prototype/index.html` view-9 — Doctor Profile. The "Availability" tab
/// deliberately does NOT reproduce the prototype's static
/// "Saturday–Thursday 09:00–20:00" weekly-schedule copy: no backend contract
/// exposes a doctor's recurring weekly template (only ad-hoc
/// `doctor_schedule_slots` rows), and inventing one would violate CLAUDE.md's
/// "No Unilateral Feature Inventions" rule. It instead shows the real next
/// few bookable slots, fetched from `GET /doctors/:id/slots`.
///
/// The favorite-star toggle is local-only UI state (plan §4, view-9 row
/// confirms no backend support exists for it) — not persisted, not faked as
/// synced.
class DoctorProfilePage extends StatefulWidget {
  const DoctorProfilePage({
    super.key,
    required this.doctorId,
    required this.api,
    required this.cache,
    required this.connectivity,
    required this.familyProfilesCubit,
    this.doctor,
  });
  final String doctorId;

  /// The doctor as the list showed them: on screen at once while the page
  /// loads the present details.
  final PublicDoctorDto? doctor;
  final ApiClient api;
  final PatientCacheStore? cache;
  final ConnectivityService connectivity;
  final FamilyProfilesCubit familyProfilesCubit;

  @override
  State<DoctorProfilePage> createState() => _DoctorProfilePageState();
}

class _DoctorProfilePageState extends State<DoctorProfilePage> {
  late final DirectoryRepository _repo;
  late final BookingRepository _bookingRepo;
  late Future<PublicDoctorDto> _future;
  PublicDoctorDto? _known;
  late Future<List<DoctorSlotDto>> _slotsFuture;

  /// The card shows a failed load. Marked handled here too, because the
  /// request can fail before the card starts listening, which Flutter would
  /// otherwise report as an uncaught error.
  Future<List<DoctorSlotDto>> _loadSlots() =>
      _bookingRepo.slots(widget.doctorId)..ignore();
  String _tab = 'about';
  bool _favorited = false;
  late final AvailabilityRefresh _availabilityRefresh;

  @override
  void dispose() {
    _availabilityRefresh.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _repo = DirectoryRepository(widget.api,
        cache: widget.cache, connectivity: widget.connectivity);
    _bookingRepo =
        BookingRepository(widget.api, connectivity: widget.connectivity);
    _known = _repo.savedDoctor(widget.doctorId) ?? widget.doctor;
    _future = _repo.doctor(widget.doctorId);
    // Asked for with the page, so the times are there when their tab opens.
    _slotsFuture = _loadSlots();
    _availabilityRefresh = AvailabilityRefresh(() {
      if (!mounted) return;
      unawaited(_refreshSlots());
      unawaited(_reloadDoctor());
    }, widget.connectivity);
  }

  void _reloadSlots() => setState(() {
        _slotsFuture = _loadSlots();
      });

  /// The present times, in place of the ones on the page; a failure leaves
  /// those (they were replaced by an error, or a loading box, each time).
  Future<void> _refreshSlots() async {
    try {
      final slots = await _loadSlots();
      if (mounted) {
        setState(() {
          _slotsFuture = SynchronousFuture(slots);
        });
      }
    } catch (_) {/* the next time */}
  }

  /// The doctor's present details, while the page stays as it is.
  Future<void> _reloadDoctor() async {
    try {
      final doctor = await _repo.doctor(widget.doctorId);
      if (!mounted) return;
      setState(() {
        _known = doctor;
        _future = SynchronousFuture(doctor);
      });
    } on ApiException catch (e) {
      // No longer listed: nobody can be booked here any more.
      if (mounted && e.status == 404) {
        setState(() {
          _future = Future.error(e)..ignore();
        });
      }
    } catch (_) {/* the next time */}
  }

  void _openBooking(PublicDoctorDto doctor, String modality) {
    final repo =
        BookingRepository(widget.api, connectivity: widget.connectivity);
    if (modality == 'CHAT') {
      showPaidChatBookingModal(context,
          doctor: doctor,
          repo: repo,
          familyProfilesCubit: widget.familyProfilesCubit);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PatientBookingPage(
        doctor: doctor,
        modality: modality,
        repo: repo,
        familyProfilesCubit: widget.familyProfilesCubit,
      ),
    ));
  }

  /// Tapping a slot in the Availability tab's preview list must land the
  /// patient in the same real booking flow the "Book Video"/"Book Chat"
  /// buttons below it already use — it is not a separate booking path. When
  /// the doctor supports only one modality, that one is opened directly;
  /// when both are supported, a short chooser decides which.
  Future<void> _handleSlotTap(PublicDoctorDto doctor) async {
    final supportsVideo = doctor.supportsVideo;
    final supportsChat = doctor.supportsChat;
    if (!supportsVideo && !supportsChat) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(AppLocalizations.of(context).doctorBookingUnavailable)));
      return;
    }
    if (supportsVideo && supportsChat) {
      final modality = await showModalBottomSheet<String>(
        context: context,
        builder: (sheetContext) => SafeArea(
          child: Wrap(children: [
            ListTile(
              leading: const Icon(Icons.videocam_outlined),
              title: Text(AppLocalizations.of(context).consultBookVideo),
              onTap: () => Navigator.of(sheetContext).pop('VIDEO'),
            ),
            ListTile(
              leading: const Icon(Icons.chat_bubble_outline),
              title: Text(AppLocalizations.of(context).consultBookChat),
              onTap: () => Navigator.of(sheetContext).pop('CHAT'),
            ),
          ]),
        ),
      );
      if (modality == null || !mounted) return;
      _openBooking(doctor, modality);
      return;
    }
    _openBooking(doctor, supportsVideo ? 'VIDEO' : 'CHAT');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _availabilityRefresh.attach(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Row(children: [
              IconButton(
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back, size: 20),
              ),
              Expanded(
                child: Column(children: [
                  Text(AppLocalizations.of(context).doctorProfileTitle,
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: PatientTokens.text)),
                  Text(AppLocalizations.of(context).doctorProfileSubtitle,
                      style: TextStyle(
                          fontSize: 11, color: PatientTokens.textSub)),
                ]),
              ),
              IconButton(
                isSelected: _favorited,
                tooltip: AppLocalizations.of(context).doctorFavourite,
                onPressed: () => setState(() => _favorited = !_favorited),
                icon: Icon(_favorited ? Icons.favorite : Icons.favorite_border,
                    color: _favorited
                        ? PatientTokens.rose
                        : PatientTokens.textSub),
              ),
            ]),
          ),
          Expanded(
            child: FutureBuilder<PublicDoctorDto>(
              future: _future,
              builder: (context, snapshot) {
                final done = snapshot.connectionState == ConnectionState.done;
                final error = done ? snapshot.error : null;
                // Without a connection the doctor stays on screen; a doctor
                // the server no longer lists does not.
                if (error != null &&
                    (_known == null ||
                        error is! ApiException ||
                        error.status != null)) {
                  return ErrorPanel(
                      AppLocalizations.of(context).doctorProfileLoadError,
                      onRetry: () => setState(
                          () => _future = _repo.doctor(widget.doctorId)));
                }
                final doctor = snapshot.data ?? _known;
                if (doctor == null) {
                  return ListView(
                    padding: const EdgeInsets.all(18),
                    children: const [SkeletonBlock(height: 220)],
                  );
                }
                return Appear(
                    child: ListView(
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                  children: [
                    DoctorProfileSummary(doctor: doctor, repo: _repo),
                    const SizedBox(height: 14),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      _TabButton(
                          label: AppLocalizations.of(context).doctorAboutTab,
                          active: _tab == 'about',
                          onTap: () => setState(() => _tab = 'about')),
                      const SizedBox(width: 8),
                      _TabButton(
                          label: AppLocalizations.of(context)
                              .doctorAvailabilityTab,
                          active: _tab == 'availability',
                          onTap: () {
                            setState(() => _tab = 'availability');
                            // They came with the page: asked again now, or
                            // tried again when that failed.
                            _slotsFuture.then((_) => _refreshSlots(),
                                onError: (_) {
                              if (mounted) _reloadSlots();
                            });
                          }),
                    ]),
                    const SizedBox(height: 10),
                    if (_tab == 'about')
                      _AboutCard(doctor: doctor)
                    else
                      _AvailabilityCard(
                          future: _slotsFuture,
                          onSelectSlot: () => _handleSlotTap(doctor),
                          onRetry: _reloadSlots),
                    const SizedBox(height: 16),
                    if (doctor.supportsVideo) ...[
                      Text(AppLocalizations.of(context).consultVideo),
                      const SizedBox(height: 8),
                      FilledButton(
                          onPressed: () => _openBooking(doctor, 'VIDEO'),
                          child: Text(
                              AppLocalizations.of(context).consultBookVideo,
                              textAlign: TextAlign.center)),
                      const SizedBox(height: 16),
                    ],
                    if (doctor.supportsChat) ...[
                      Text(AppLocalizations.of(context).consultChat),
                      const SizedBox(height: 8),
                      OutlinedButton(
                          onPressed: () => _openBooking(doctor, 'CHAT'),
                          child: Text(
                              AppLocalizations.of(context).consultBookChat,
                              textAlign: TextAlign.center)),
                    ],
                  ],
                ));
              },
            ),
          ),
        ]),
      ),
    );
  }
}

class DoctorProfileSummary extends StatelessWidget {
  const DoctorProfileSummary(
      {super.key, required this.doctor, required this.repo});
  final PublicDoctorDto doctor;
  final DirectoryRepository repo;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(children: [
      DoctorPhotoAvatar.forDoctor(doctor: doctor, repo: repo, radius: 36),
      const SizedBox(height: 16),
      Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(doctor.displayName,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge)),
      const SizedBox(height: 8),
      Text(patientSpecialtyLabel(l, doctor.primarySpecialty),
          textAlign: TextAlign.center),
      const SizedBox(height: 12),
      Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            Icon(Icons.verified_outlined,
                color: PatientTokens.primary,
                size: 18,
                semanticLabel: l.profileVerified),
            Text(l.profileVerified,
                style: const TextStyle(color: PatientTokens.primary))
          ]),
      const SizedBox(height: 16),
      Text(doctor.currentHospital, textAlign: TextAlign.center),
      const SizedBox(height: 4),
      Text(l.profileExperienceLine(doctor.experienceYears.toString())),
    ]);
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton(
      {required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: active ? PatientTokens.primaryLight : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: active ? PatientTokens.primary : Colors.transparent),
          ),
          child: Text(label,
              style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: active
                      ? PatientTokens.primaryDark
                      : PatientTokens.textSub)),
        ),
      );
}

class _AboutCard extends StatelessWidget {
  const _AboutCard({required this.doctor});
  final PublicDoctorDto doctor;
  @override
  Widget build(BuildContext context) => PatientCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              AppLocalizations.of(context)
                  .doctorAboutTitle(_shortName(doctor.displayName)),
              style: const TextStyle(
                  fontWeight: FontWeight.w800, color: PatientTokens.text)),
          const SizedBox(height: 6),
          Text(
              '${doctor.qualifications.join(', ')}${doctor.qualifications.isNotEmpty ? ' — ' : ''}'
              '${AppLocalizations.of(context).doctorPractice(doctor.currentHospital, doctor.licenseCountry)}',
              style: const TextStyle(
                  fontSize: 11.5, color: PatientTokens.textSub, height: 1.5)),
          const Divider(height: 24),
          Text(AppLocalizations.of(context).profileCredentials,
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(doctor.licenseNumber.startsWith(doctor.licenseAuthority)
              ? doctor.licenseNumber
              : '${doctor.licenseAuthority} - ${doctor.licenseNumber}'),
        ]),
      );

  /// First name without any "Dr"/"Dr." title, for "About Dr. {name}" (a
  /// registered name such as "Dr Jane Doe" previously produced "Dr. Dr").
  String _shortName(String fullName) {
    final parts = fullName
        .trim()
        .replaceFirst(RegExp(r'^dr\.?\s+', caseSensitive: false), '')
        .split(RegExp(r'\s+'));
    return parts.isEmpty || parts.first.isEmpty ? fullName : parts.first;
  }
}

class _AvailabilityCard extends StatelessWidget {
  const _AvailabilityCard(
      {required this.future,
      required this.onSelectSlot,
      required this.onRetry});
  final Future<List<DoctorSlotDto>> future;

  /// Loads the times again after a failure.
  final VoidCallback onRetry;

  /// Tapping any slot in this preview starts the real booking flow (see
  /// `_DoctorProfilePageState._handleSlotTap`) — this list is not a separate,
  /// inert read-only view from the "Book Video"/"Book Chat" buttons below it.
  final VoidCallback onSelectSlot;
  @override
  Widget build(BuildContext context) => PatientCard(
        child: FutureBuilder<List<DoctorSlotDto>>(
          future: future,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SkeletonBlock(height: 60);
            }
            // A failed request is not "no slots" (bug audit F15).
            if (snapshot.hasError) {
              final error = snapshot.error;
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        error is ApiException
                            ? error.userMessage
                            : AppLocalizations.of(context).errSlotsLoad,
                        style: TextStyle(color: PatientTokens.textSub)),
                    TextButton(
                        key: const ValueKey('doctor-slots-retry'),
                        onPressed: onRetry,
                        child: Text(AppLocalizations.of(context).retryButton)),
                  ]);
            }
            final slots = snapshot.data ?? const <DoctorSlotDto>[];
            if (slots.isEmpty) {
              return Text(AppLocalizations.of(context).doctorNoSlots,
                  style: TextStyle(color: PatientTokens.textSub));
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    AppLocalizations.of(context)
                        .doctorSlotCount(slots.length.toString()),
                    style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: PatientTokens.text)),
                const SizedBox(height: 8),
                for (final slot in slots.take(5))
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: onSelectSlot,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(children: [
                          Expanded(
                              child: Text(_format(slot.startTime),
                                  style: const TextStyle(
                                      fontSize: 12,
                                      color: PatientTokens.textSub))),
                          Icon(Icons.chevron_right,
                              size: 16, color: PatientTokens.textSub),
                        ]),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      );

  String _format(DateTime t) => '${t.day}/${t.month} • ${formatTimeEat(t)}';
}
