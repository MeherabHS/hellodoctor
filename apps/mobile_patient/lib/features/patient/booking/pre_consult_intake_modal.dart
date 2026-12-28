// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/media/camera_return.dart';
import '../../../core/network/api_client.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/validation/upload_validation.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../l10n/app_localizations.dart';
import 'booking_models.dart';
import 'booking_repository.dart';
import '../../../core/widgets/photo_review.dart';
import '../../../core/widgets/hold_to_confirm.dart';

/// `docs/design/prototype/index.html`'s `#preConsultIntakeModal`. Copy is corrected from
/// the prototype's stale "Up to 5 Max" to the real, current
/// 1–20-photos-per-consultation business rule (`CLAUDE.md` §2.3,
/// `kPatientMaxImagesPerConsultation`) — plan §4's view-4/intake-modal row
/// calls this out explicitly as a fidelity fix, not a deviation. Photos are
/// made small enough in the photo check (`photoToSend`), and what goes in one
/// request follows the speed of the connection.
class PreConsultIntakeModal extends StatefulWidget {
  const PreConsultIntakeModal({
    super.key,
    required this.doctorName,
    required this.appointmentId,
    required this.repo,
  });
  final String doctorName, appointmentId;
  final BookingRepository repo;

  @override
  State<PreConsultIntakeModal> createState() => _PreConsultIntakeModalState();
}

class _PickedFile {
  _PickedFile(this.name, this.mimeType, this.bytes);
  final String name, mimeType;
  final Uint8List bytes;
}

/// Best-effort deletion of image_picker's own on-disk cache copy at [path].
/// CLAUDE.md requires prescription/lab PHI photos not be left in generic
/// disk caches; once an image_picker XFile's bytes are read into memory (or
/// picking is abandoned because the type is invalid), this app has no
/// further use for the plugin's temp file. Extracted as a standalone
/// function so it's directly unit-testable without driving image_picker's
/// platform channel. Failures are swallowed — cleanup must never surface to
/// the UI or block the pick flow. Also used by the consultation chat's
/// image attachment.
Future<void> deletePickedSourceFile(String path) async {
  try {
    final f = File(path);
    if (await f.exists()) await f.delete();
  } catch (_) {
    // best-effort only
  }
}

/// Best-effort cleanup after a file_picker pick attempt. Deliberately never
/// touches [path] directly with a raw delete — file_picker can in principle
/// hand back a path outside its own managed cache depending on
/// platform/options, so only the plugin's own `clearTemporaryFiles()` API
/// (injectable here for testing) is used, which only ever clears
/// file_picker's own managed temp files and never a user's external
/// original.
@visibleForTesting
Future<void> cleanupFilePickerTemp({
  Future<void> Function() clearFilePickerTemp = _clearFilePickerTempFiles,
}) async {
  try {
    await clearFilePickerTemp();
  } catch (_) {
    // best-effort only
  }
}

Future<void> _clearFilePickerTempFiles() async {
  await FilePicker.platform.clearTemporaryFiles();
}

class _PreConsultIntakeModalState extends State<PreConsultIntakeModal> {
  final List<_PickedFile> _files = [];
  bool _uploading = false;
  String? _error;
  bool _done = false;

  /// Base64 bytes the next request may carry, from the speed of the last one.
  int _requestLimit = kIntakeFirstRequestBytes;

  /// What is sent, from 0 to 1, and which file is on its way.
  double _progress = 0;
  int _sending = 0, _sendingOf = 0;

  /// Pages already sent for this consultation. A failed load leaves this
  /// empty and editable, which is the pre-existing behaviour (the server
  /// still enforces the cap and the window on upload).
  List<IntakeUploadDto> _uploaded = const [];
  bool _editable = true;

  /// How many pages the server has for this consultation, once it said so.
  int? _onServer;

  /// Files sent without an answer, and how many pages the server had before.
  ({List<_PickedFile> files, int had})? _unanswered;

  /// Files can be added or removed only while no upload is running, so what
  /// is uploaded is exactly what is listed (bug audit F7).
  bool get _canChange => _editable && !_uploading;
  String? _removingId;

  int get _total => _uploaded.length + _files.length;
  bool get _hasRoom => _total < kPatientMaxImagesPerConsultation;

  @override
  void initState() {
    super.initState();
    _openWithPhoto();
  }

  CameraReturn get _camera => CameraReturn(widget.repo.api);
  String get _photoPlace => 'intake:${widget.appointmentId}';

  /// With the photo taken here when Android closed the app behind the camera.
  Future<void> _openWithPhoto() async {
    await _loadUploaded();
    final photos = await _camera.collect(_photoPlace);
    if (photos.isEmpty || !mounted || !_canChange) return;
    await _pick(() => _addXFile(photos.first));
  }

  Future<void> _loadUploaded() async {
    try {
      final result = await widget.repo.intakeUploads(widget.appointmentId);
      if (!mounted) return;
      final sent = _unanswered;
      setState(() {
        _uploaded = result.documents;
        _editable = result.editable;
        _onServer = result.documents.length;
        // The files arrived and only the answer was lost: sending them again,
        // together with others or without one of them, would store them twice.
        if (sent != null &&
            result.documents.length >= sent.had + sent.files.length) {
          _unanswered = null;
          _files.removeWhere(sent.files.contains);
          if (_files.isEmpty) {
            _error = null;
            _done = true;
          }
        }
      });
    } catch (_) {
      // Non-blocking: the sheet still works as an upload-only form.
    }
  }

  Future<void> _removeUploaded(IntakeUploadDto doc) async {
    if (_removingId != null || _uploading) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await confirmByHold(context,
        title: l10n.intakeRemoveUploadedTitle,
        message: l10n.intakeRemoveUploadedBody,
        holdLabel: l10n.intakeRemoveHold,
        keepLabel: MaterialLocalizations.of(context).cancelButtonLabel,
        icon: Icons.delete_outline_rounded,
        time: HoldTime.medium);
    if (!confirmed || !mounted) return;
    setState(() {
      _removingId = doc.id;
      _error = null;
    });
    try {
      await widget.repo.removeIntake(widget.appointmentId, doc.id);
      if (!mounted) return;
      final sent = _unanswered;
      setState(() {
        _uploaded = _uploaded.where((d) => d.id != doc.id).toList();
        if (_onServer != null) _onServer = _onServer! - 1;
        if (sent != null) _unanswered = (files: sent.files, had: sent.had - 1);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e is ApiException
          ? e.userMessage
          : AppLocalizations.of(context).intakeRemoveError);
      // A 409 means the window closed; refresh so the sheet locks.
      unawaited(_loadUploaded());
    } finally {
      if (mounted) setState(() => _removingId = null);
    }
  }

  String? _mimeFromPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    return null;
  }

  /// Adds one picked file. A photo is shown first so it can be turned upright
  /// (product owner, 2026-12-23); [position] of [total] labels one of several.
  Future<void> _addXFile(XFile file, {int position = 1, int total = 1}) async {
    final mime = file.mimeType ?? _mimeFromPath(file.path);
    if (mime == null || !kAllowedIntakeMimeTypes.contains(mime)) {
      setState(
          () => _error = AppLocalizations.of(context).intakeInvalidFileType);
      unawaited(deletePickedSourceFile(file.path));
      return;
    }
    final bytes = await file.readAsBytes();
    // Bytes are now safely in memory; the plugin's on-disk cache copy is no
    // longer needed regardless of whether this file is accepted or rejected
    // for being over the per-consultation cap below.
    unawaited(deletePickedSourceFile(file.path));
    if (!mounted) return;
    if (_uploading) return;
    var type = mime;
    var data = bytes;
    if (_hasRoom && mime.startsWith('image/')) {
      final photo = await reviewPhoto(context, bytes, mime,
          position: position, total: total);
      if (photo == null || !mounted || _uploading) return;
      type = photo.mimeType;
      data = photo.bytes;
    }
    setState(() {
      _error = null;
      if (_hasRoom) {
        _files.add(_PickedFile(file.name, type, data));
      } else {
        _error = AppLocalizations.of(context)
            .intakeMaxFilesReached(kPatientMaxImagesPerConsultation);
      }
    });
  }

  /// Runs a picker. A refusal or plugin error (camera permission denied, no
  /// camera, unreadable file) shows a message instead of failing silently
  /// (bug audit F22).
  Future<void> _pick(Future<void> Function() pick) async {
    try {
      await pick();
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = AppLocalizations.of(context).intakePickFailed);
    }
  }

  Future<void> _pickGallery() async {
    final picked = await ImagePicker()
        .pickMultiImage(imageQuality: 85, maxWidth: 2000, maxHeight: 2000);
    for (var i = 0; i < picked.length; i++) {
      await _addXFile(picked[i], position: i + 1, total: picked.length);
    }
  }

  Future<void> _pickCamera() async {
    final picked = await _camera.pick(_photoPlace, ImageSource.camera);
    if (picked != null) await _addXFile(picked);
  }

  Future<void> _pickPdf() async {
    final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
        withData: true);
    final file = result?.files.single;
    // file_picker's own temp/cache copy (if any was created for this pick)
    // is never needed again once `bytes` has been read into memory here.
    unawaited(cleanupFilePickerTemp());
    if (file?.bytes == null || _uploading || !mounted) return;
    setState(() {
      _error = null;
      if (file!.bytes!.length > kIntakePdfBytes) {
        _error = AppLocalizations.of(context)
            .intakePdfTooLarge(kIntakePdfBytes ~/ (1024 * 1024));
      } else if (_hasRoom) {
        _files.add(_PickedFile(file.name, 'application/pdf', file.bytes!));
      } else {
        _error = AppLocalizations.of(context)
            .intakeMaxFilesReached(kPatientMaxImagesPerConsultation);
      }
    });
  }

  void _remove(int index) {
    if (_uploading) return;
    setState(() => _files.removeAt(index));
  }

  Future<void> _submit() async {
    if (_files.isEmpty || _uploading) return;
    setState(() {
      _uploading = true;
      _error = null;
      _progress = 0;
      _sending = 1;
      _sendingOf = _files.length;
    });
    if (_unanswered != null) {
      await _loadUploaded();
      if (!mounted) return;
      setState(() => _sendingOf = _files.length);
    }
    final all = _files.fold(0, (sum, f) => sum + f.bytes.length);
    var arrived = 0;
    var sentSome = false;
    var group = const <_PickedFile>[];
    try {
      // In requests that fit the server's limit (bug audit backend 3) and
      // this connection. Each request that arrives leaves the list, so after
      // a failure a retry sends only what is still listed, in the same
      // groups: an unanswered request is then recognised by the server.
      while (_files.isNotEmpty) {
        final take = intakeBatchLength(_files.map((f) => f.bytes.length),
            limit: _requestLimit);
        group = _files.take(take).toList();
        final size = group.fold(0, (sum, f) => sum + f.bytes.length);
        final payload = group
            .map((f) => encodeIntakeFile(mimeType: f.mimeType, bytes: f.bytes))
            .toList();
        final clock = Stopwatch()..start();
        await widget.repo.uploadIntake(widget.appointmentId, payload,
            onSendProgress: (sent, total) {
          if (!mounted || total <= 0 || all == 0) return;
          setState(() => _progress = (arrived + size * sent / total) / all);
        });
        if (!mounted) return;
        _requestLimit = nextIntakeLimit(size * 4 ~/ 3, clock.elapsed);
        arrived += size;
        setState(() {
          _files.removeRange(0, take);
          _sending += take;
          _unanswered = null;
          if (_onServer != null) _onServer = _onServer! + take;
        });
        sentSome = true;
      }
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _done = true;
      });
    } catch (e) {
      if (!mounted) return;
      // It never arrived whole, so the retry may go one file at a time.
      if (e is ApiException && e.uploadNotReceived) _requestLimit = 1;
      final had = _onServer;
      if (e is ApiException && e.outcomeUnknown && had != null) {
        _unanswered = (files: group, had: had);
      }
      setState(() {
        _uploading = false;
        _error = e is ApiException
            ? e.userMessage
            : AppLocalizations.of(context).intakeUploadError;
      });
      // What did arrive is listed under "Already uploaded".
      if (sentSome || _unanswered != null) unawaited(_loadUploaded());
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: EdgeInsets.only(
          left: 18,
          right: 18,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.88),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(
                child: Text(l10n.bookingAttachRecords,
                    style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: PatientTokens.text)),
              ),
              IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close, size: 18)),
            ]),
            Text(l10n.intakeInstructions(_shortName(widget.doctorName)),
                style: const TextStyle(
                    fontSize: 11.5, color: PatientTokens.textSub, height: 1.4)),
            const SizedBox(height: 12),
            if (_done)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Column(children: [
                  const Icon(Icons.check_circle,
                      color: PatientTokens.primary, size: 36),
                  const SizedBox(height: 8),
                  Text(l10n.intakeSuccessMessage,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: PatientTokens.text)),
                ]),
              )
            else
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InkWell(
                          onTap: _canChange ? () => _pick(_pickGallery) : null,
                          borderRadius:
                              BorderRadius.circular(PatientTokens.cardRadius),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: PatientTokens.surfaceAlt,
                              borderRadius: BorderRadius.circular(
                                  PatientTokens.cardRadius),
                              border: Border.all(
                                  color: PatientTokens.border,
                                  style: BorderStyle.solid),
                            ),
                            child: Column(children: [
                              const Icon(Icons.upload_file,
                                  color: PatientTokens.primaryDark, size: 26),
                              const SizedBox(height: 8),
                              Text(
                                  l10n.intakeUploadPrompt(
                                      kPatientMaxImagesPerConsultation),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: PatientTokens.text,
                                      fontSize: 12.5)),
                            ]),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed:
                                  _canChange ? () => _pick(_pickCamera) : null,
                              icon: const Icon(Icons.camera_alt_outlined,
                                  size: 16),
                              label: Text(l10n.cameraButton),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed:
                                  _canChange ? () => _pick(_pickPdf) : null,
                              icon: const Icon(Icons.picture_as_pdf_outlined,
                                  size: 16),
                              label: Text(l10n.pdfButton),
                            ),
                          ),
                        ]),
                        if (_uploaded.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Text(l10n.intakeUploadedPages,
                              style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: PatientTokens.textSub)),
                          const SizedBox(height: 8),
                          for (final doc in _uploaded)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: PatientCard(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                child: Row(children: [
                                  Icon(
                                      doc.isPdf
                                          ? Icons.picture_as_pdf
                                          : Icons.image_outlined,
                                      size: 18,
                                      color: PatientTokens.primaryDark),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                        l10n.intakeUploadedPage(doc.pageNumber),
                                        style: const TextStyle(fontSize: 12)),
                                  ),
                                  if (_editable)
                                    _removingId == doc.id
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2))
                                        : IconButton(
                                            key: ValueKey(
                                                'intake-remove-${doc.id}'),
                                            tooltip: l10n.intakeRemoveConfirm,
                                            onPressed: () =>
                                                _removeUploaded(doc),
                                            icon: const Icon(
                                                Icons.delete_outline,
                                                size: 18,
                                                color: PatientTokens.danger),
                                            padding: EdgeInsets.zero,
                                            constraints:
                                                const BoxConstraints()),
                                ]),
                              ),
                            ),
                        ],
                        if (!_editable) ...[
                          const SizedBox(height: 8),
                          Text(l10n.intakeUploadsLocked,
                              style: const TextStyle(
                                  fontSize: 11.5,
                                  color: PatientTokens.textSub)),
                        ],
                        if (_files.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(l10n.intakeAttachedPages,
                                    style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                        color: PatientTokens.textSub)),
                                StatusChip(l10n.intakeFileCountChip(
                                    _total, kPatientMaxImagesPerConsultation)),
                              ]),
                          const SizedBox(height: 8),
                          for (var i = 0; i < _files.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: PatientCard(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                child: Row(children: [
                                  Icon(
                                      _files[i].mimeType == 'application/pdf'
                                          ? Icons.picture_as_pdf
                                          : Icons.image_outlined,
                                      size: 18,
                                      color: PatientTokens.primaryDark),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(_files[i].name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12)),
                                  ),
                                  IconButton(
                                      onPressed:
                                          _uploading ? null : () => _remove(i),
                                      tooltip: l10n.intakeRemoveConfirm,
                                      icon: const Icon(Icons.close, size: 16)),
                                ]),
                              ),
                            ),
                        ],
                        if (_error != null) ...[
                          const SizedBox(height: 8),
                          InlineError(_error!),
                        ],
                      ]),
                ),
              ),
            if (_uploading) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                  value: _progress.clamp(0, 1).toDouble(),
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                  color: PatientTokens.primary,
                  backgroundColor: PatientTokens.border),
              const SizedBox(height: 6),
              Text(l10n.intakeSending(_sending, _sendingOf),
                  style: const TextStyle(
                      fontSize: 12, color: PatientTokens.textSub)),
            ],
            const SizedBox(height: 14),
            if (_done)
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  style: FilledButton.styleFrom(
                      backgroundColor: PatientTokens.primary),
                  child: Text(l10n.doneButton),
                ),
              )
            else
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _editable &&
                          _files.isNotEmpty &&
                          isValidIntakeImageCount(_total) &&
                          !_uploading &&
                          _removingId == null
                      ? _submit
                      : null,
                  style: FilledButton.styleFrom(
                      backgroundColor: PatientTokens.primary),
                  child: _uploading
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(l10n.intakeAttachContinue),
                ),
              ),
            if (!_done)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: Text(l10n.intakeSkipPrompt,
                        style: const TextStyle(
                            fontSize: 11, color: PatientTokens.textSub)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _shortName(String fullName) {
    final parts = fullName.replaceAll('Dr.', '').trim().split(RegExp(r'\s+'));
    return parts.isEmpty ? fullName : parts.first;
  }
}
