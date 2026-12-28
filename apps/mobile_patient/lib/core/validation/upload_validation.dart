// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:convert';
import 'dart:typed_data';

/// Pre-consultation intake upload contract — mirrors
/// `services/backend/src/services/prescription_service.rs`'s
/// `PATIENT_MAX_IMAGES_PER_CONSULTATION = 20` exactly, scoped per-appointment
/// (per-consultation), never lifetime/account-wide, never summed across
/// consultations, per CLAUDE.md's business rule.
const int kPatientMaxImagesPerConsultation = 20;
const int kPatientMinImagesPerConsultation = 1;

/// Deliberately does NOT replicate the backend's per-image compression
/// math here. `services/backend/src/services/upload_security_service.rs`
/// already guarantees every accepted image independently fits
/// `MAX_PRESCRIPTION_IMAGE_BYTES = 600 * 1024` bytes server-side, and never
/// rejects an upload for being hard to compress — only for genuinely invalid
/// content (wrong magic bytes, dangerous PDF markers). Client-side logic only
/// needs to produce accurate "1 to 20 photos" copy and a count/mime
/// pre-check; the server is the sole source of truth on size.
const Set<String> kAllowedIntakeMimeTypes = {
  'image/jpeg',
  'image/png',
  'application/pdf',
};

/// Whether [count] selected files satisfy the per-consultation count bound.
bool isValidIntakeImageCount(int count) =>
    count >= kPatientMinImagesPerConsultation &&
    count <= kPatientMaxImagesPerConsultation;

/// How many of [count] selected files must be dropped (via
/// `removePatientPrescriptionImage`-equivalent UI, mirroring the prototype's
/// `#preConsultIntakeModal`) to fit the cap. Zero if already within bounds.
int excessIntakeImageCount(int count) =>
    count > kPatientMaxImagesPerConsultation
        ? count - kPatientMaxImagesPerConsultation
        : 0;

/// Base64 text sent per intake request: under the server's 10 MiB buffer for
/// requests with an Idempotency-Key, with room for the JSON around it. Up to
/// 20 photos can run to 20-30 MB, so they go in several requests (bug audit
/// backend 3).
const int kIntakeRequestBytes = 8 * 1024 * 1024;

/// How many of the next files, by raw size, go in one request: as many as fit
/// [limit] once base64-encoded, and always at least one.
int intakeBatchLength(Iterable<int> rawSizes,
    {int limit = kIntakeRequestBytes}) {
  var total = 0;
  var count = 0;
  for (final size in rawSizes) {
    final encoded = (size + 2) ~/ 3 * 4;
    if (count > 0 && total + encoded > limit) break;
    total += encoded;
    count++;
  }
  return count;
}

/// The first request is small, so one slow phone does not lose a big one: how
/// long it takes decides the size of the next ([nextIntakeLimit]).
const int kIntakeFirstRequestBytes = 1024 * 1024;

/// Largest PDF that fits one request once base64-encoded.
const int kIntakePdfBytes = 7 * 1024 * 1024;

/// How much the next request may carry after [sent] base64 bytes took [took]:
/// what this connection sends in about 35 seconds, half of what the server
/// waits for, and never more than [kIntakeRequestBytes].
int nextIntakeLimit(int sent, Duration took) =>
    (sent * 35000 ~/ (took.inMilliseconds < 1 ? 1 : took.inMilliseconds))
        .clamp(1, kIntakeRequestBytes);

/// Builds one `{mime_type, base64_content}` entry for
/// `POST /appointments/:id/prescriptions`'s JSON body (NOT multipart — see
/// `services/backend/src/api/v1/prescription_handlers.rs`'s
/// `PatientIntakeUploadRequest`/`FileData`). Throws [ArgumentError] for a mime
/// type outside [kAllowedIntakeMimeTypes] rather than silently sending a
/// value the backend's magic-byte check would reject anyway.
Map<String, String> encodeIntakeFile({
  required String mimeType,
  required Uint8List bytes,
}) {
  if (!kAllowedIntakeMimeTypes.contains(mimeType)) {
    throw ArgumentError.value(
        mimeType, 'mimeType', 'Not an allowed intake image mime type.');
  }
  return {
    'mime_type': mimeType,
    'base64_content': base64Encode(bytes),
  };
}
