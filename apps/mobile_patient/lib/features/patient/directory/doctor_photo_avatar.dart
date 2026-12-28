// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../core/device/picture_memory.dart';
import '../../../core/cache/saved_photos.dart';
import '../../../core/theme/tokens.dart';
import 'directory_models.dart';
import 'directory_repository.dart';

/// Read-only circular avatar for a doctor's photo, shown to patients on the
/// home screen, doctor directory listings, and the doctor profile page.
/// Takes primitives rather than a full [PublicDoctorDto] so screens that
/// only have an appointment summary (home's upcoming-consultation card) can
/// use it too, not only screens with the full directory DTO. Falls back to
/// initials only when the doctor genuinely has no photo set
/// ([hasPhoto] == false) or the fetch fails — never while a real photo is
/// still loading, to avoid an initials-then-photo flash. Kept in
/// [SavedPhotos] under the doctor and [photoUpdatedAt]: a changed photo is
/// always fetched, and the same photo is downloaded once.
class DoctorPhotoAvatar extends StatefulWidget {
  const DoctorPhotoAvatar({
    super.key,
    required this.doctorId,
    required this.initials,
    required this.hasPhoto,
    required this.photoUpdatedAt,
    required this.repo,
    this.radius = 28,
  });

  factory DoctorPhotoAvatar.forDoctor({
    Key? key,
    required PublicDoctorDto doctor,
    required DirectoryRepository repo,
    double radius = 28,
  }) =>
      DoctorPhotoAvatar(
        key: key,
        doctorId: doctor.id,
        initials: doctor.initials,
        hasPhoto: doctor.hasPhoto,
        photoUpdatedAt: doctor.photoUpdatedAt,
        repo: repo,
        radius: radius,
      );

  final String doctorId;
  final String initials;
  final bool hasPhoto;
  final DateTime? photoUpdatedAt;

  static String _key(String doctorId, DateTime? updatedAt) =>
      '/doctors/$doctorId/photo?v=${updatedAt?.toIso8601String() ?? ''}';

  /// Downloads [doctor]'s photo before a page shows it.
  static Future<void> ready(DirectoryRepository repo, PublicDoctorDto doctor) =>
      SavedPhotos.load(_key(doctor.id, doctor.photoUpdatedAt),
          () => repo.fetchDoctorPhotoBytes(doctor.id),
          fixed: doctor.photoUpdatedAt != null);
  final DirectoryRepository repo;
  final double radius;

  @override
  State<DoctorPhotoAvatar> createState() => _DoctorPhotoAvatarState();
}

class _DoctorPhotoAvatarState extends State<DoctorPhotoAvatar> {
  Uint8List? _bytes;

  String get _cacheKey =>
      DoctorPhotoAvatar._key(widget.doctorId, widget.photoUpdatedAt);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant DoctorPhotoAvatar old) {
    super.didUpdateWidget(old);
    if (old.doctorId != widget.doctorId ||
        old.photoUpdatedAt != widget.photoUpdatedAt) {
      _bytes = null;
      _load();
    }
  }

  Future<void> _load() async {
    if (!widget.hasPhoto) return;
    // Fixed before the download: the avatar may show another doctor by the
    // time it ends (bug audit F27: the photo was then cached and shown under
    // the wrong doctor).
    final key = _cacheKey;
    final doctorId = widget.doctorId;
    _bytes = SavedPhotos.peek(key);
    try {
      final bytes = await SavedPhotos.load(
          key, () => widget.repo.fetchDoctorPhotoBytes(doctorId),
          fixed: widget.photoUpdatedAt != null);
      if (mounted && key == _cacheKey && !identical(bytes, _bytes)) {
        setState(() => _bytes = bytes);
      }
    } catch (_) {
      // Best-effort only — initials remain the fallback.
    }
  }

  @override
  Widget build(BuildContext context) => CircleAvatar(
        radius: widget.radius,
        backgroundColor: PatientTokens.surfaceSubtle,
        backgroundImage: _bytes != null
            ? SmallPhoto(_bytes!,
                size: widget.radius * 2,
                density: MediaQuery.devicePixelRatioOf(context))
            : null,
        child: _bytes != null
            ? null
            : Text(widget.initials,
                style: TextStyle(
                    fontSize: widget.radius * 0.6,
                    fontWeight: FontWeight.w600,
                    color: PatientTokens.primaryDark)),
      );
}
