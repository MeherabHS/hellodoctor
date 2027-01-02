// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Smart Rx: prescription pages, scanner and dispatch flow. Part of doctor_pages.dart.
part of 'doctor_pages.dart';

enum _PageStatus { pending, uploading, done, failed }

class _RxPage {
  _RxPage(this.file, {this.fromFilePicker = false});
  final XFile file;

  /// True when this page's on-disk file was created by file_picker
  /// (pickFile()) rather than image_picker (pick()) — cleanup for the two
  /// plugins uses different, plugin-safe mechanisms (see _cleanupPage).
  final bool fromFilePicker;
  _PageStatus status = _PageStatus.pending;
  String? error;

  /// Fraction sent so far (0.0-1.0) while `status == uploading`, from the
  /// real `onSendProgress` byte counter — null only before the first
  /// progress event arrives (or if the total size is unknown), in which case
  /// the UI falls back to an indeterminate spinner rather than a fake value.
  double? progress;
  bool get isPdf => file.path.toLowerCase().endsWith('.pdf');

  /// Its id on the server, once it is known to be there.
  String? id;

  /// It left the phone and no clear answer came back, so the server may have
  /// it although it says "Failed" here.
  bool unsure = false;
  bool checking = false;
}

/// Which stored page a failed one is (edge cases 2027-01-01, EC-09): its id,
/// '' when it never arrived, null when nobody can tell. [before] is what the
/// server had when the consultation was opened, [known] the pages confirmed
/// since, [unsure] how many pages here have no clear answer.
@visibleForTesting
String? arrivedRxPage(
    {required Set<String>? before,
    required Set<String>? now,
    required Set<String> known,
    required int unsure}) {
  if (before == null || now == null) return null;
  final extra = now.difference(before).difference(known);
  if (extra.isEmpty) return '';
  return extra.length >= unsure ? extra.first : null;
}

/// Best-effort cleanup of one picked Rx page's on-disk file. Extracted as a
/// standalone, plugin-call-injectable function (rather than inlined in
/// `_ScannerState`) so its "never raw-delete a file_picker-sourced path"
/// safety property is directly unit-testable without needing to drive
/// image_picker/file_picker's platform channels.
///
/// Only ever deletes a file HelloDoctor itself is responsible for cleaning
/// up:
/// - image_picker-sourced pages (`fromFilePicker: false`): the plugin's own
///   app-cache-dir copy, via a direct delete of the exact path the plugin
///   handed back.
/// - file_picker-sourced pages (`fromFilePicker: true`): NEVER deleted by
///   path directly — file_picker can in principle surface a path outside its
///   managed cache depending on platform/options. Instead this calls the
///   plugin's own `clearTemporaryFiles()` API, which only ever clears
///   file_picker's own managed temp files and never a user's external
///   original. That call is skipped while `otherFilePickerPagesPending` is
///   true, so a batch of several file_picker-sourced pages doesn't pull a
///   file out from under a sibling still awaiting upload.
///
/// Failures are swallowed — cleanup must never surface to the UI or affect
/// upload/removal outcome.
@visibleForTesting
Future<void> cleanupPickedRxFile({
  required String path,
  required bool fromFilePicker,
  required bool otherFilePickerPagesPending,
  Future<void> Function() clearFilePickerTemp = _clearFilePickerTempFiles,
}) async {
  try {
    if (fromFilePicker) {
      if (!otherFilePickerPagesPending) await clearFilePickerTemp();
    } else {
      final f = File(path);
      if (await f.exists()) await f.delete();
    }
  } catch (_) {
    // best-effort only
  }
}

Future<void> _clearFilePickerTempFiles() async {
  await FilePicker.platform.clearTemporaryFiles();
}

const _maxRxPages = 5;

/// Whether a prescription can be dispatched for [a] now (product owner,
/// 2026-11-24, the same rule the server enforces): a consultation that has
/// started, or a completed one inside the 24-hour window whose Rx decision
/// is not yet recorded. Never before the patient is seen; once dispatched
/// (or "no Rx needed"), never again.
bool rxDispatchAllowed(AppointmentDto a, [DateTime? now]) =>
    rxConsultationStarted(a, now) || rxWindowOpen(a, now);

/// The consultation has started, as the server decides it: a video call
/// both apps joined (or IN_CONSULTATION), or a chat in which both the doctor
/// and the patient have written. Without the server's decision (older
/// backend): IN_CONSULTATION, or a chat whose window has opened.
bool rxConsultationStarted(AppointmentDto a, [DateTime? now]) {
  final rx = a.rx;
  if (rx != null) {
    return a.status != 'COMPLETED' && rx.allowed;
  }
  if (a.status == 'IN_CONSULTATION') return true;
  if (!a.isChat || !const ['CONFIRMED', 'WAITING'].contains(a.status)) {
    return false;
  }
  final opens =
      a.join?.joinOpenAt ?? a.start?.subtract(const Duration(minutes: 15));
  return opens != null &&
      !(now ?? ServerClock.now()).toUtc().isBefore(opens.toUtc());
}

/// Hours left in a completed consultation's 24-hour prescription window.
int? rxHoursLeft(AppointmentDto a, [DateTime? now]) {
  final left = rxTimeLeft(a, now);
  if (left == null) return null;
  return left.isNegative ? 0 : (left.inMinutes / 60).ceil();
}

/// Time left in a completed consultation's 24-hour prescription window, by
/// the server's deadline and clock.
Duration? rxTimeLeft(AppointmentDto a, [DateTime? now]) {
  final ended = DateTime.tryParse(a.completedAt ?? '') ?? a.end;
  final closes =
      a.rx?.closesAt ?? ended?.toUtc().add(const Duration(hours: 24));
  if (closes == null) return null;
  return closes.difference((now ?? ServerClock.now()).toUtc());
}

/// A completed consultation with under an hour left in its window.
bool rxClosingSoon(AppointmentDto a, [DateTime? now]) {
  if (a.status != 'COMPLETED') return false;
  final left = rxTimeLeft(a, now);
  return left != null && !left.isNegative && left < const Duration(hours: 1);
}

/// A sent prescription is final; the doctor adds a correction note that the
/// patient sees in Health Records (product owner, 2026-11-24).
Future<void> addRxCorrection(BuildContext context, AppointmentDto a) async {
  final note = await showDialog<String>(
      context: context,
      builder: (_) => _RxCorrectionDialog(patient: a.patientName));
  if (note == null || !context.mounted) return;
  try {
    await context
        .read<DoctorCubit>()
        .repo
        .addPrescriptionCorrection(a.id, note);
    if (context.mounted) {
      showMessage(context, 'Note sent to the patient.');
    }
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

class _RxCorrectionDialog extends StatefulWidget {
  const _RxCorrectionDialog({this.patient});
  final String? patient;
  @override
  State<_RxCorrectionDialog> createState() => _RxCorrectionDialogState();
}

class _RxCorrectionDialogState extends State<_RxCorrectionDialog> {
  final controller = TextEditingController();
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: const Text('Add a correction note'),
          content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
                'The prescription for ${widget.patient ?? 'this patient'} cannot be changed. Your note is shown to the patient with it and they are notified.',
                style: TextStyle(color: context.care.textSub)),
            const SizedBox(height: 12),
            TextField(
                controller: controller,
                autofocus: true,
                maxLength: 1000,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(
                    hintText:
                        'For example: take the tablets twice a day, not three times.',
                    border: OutlineInputBorder())),
          ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () {
                  final text = controller.text.trim();
                  if (text.length >= 3) Navigator.pop(context, text);
                },
                child: const Text('Send note')),
          ]);
}

/// Why [a] cannot take a prescription now, in words.
String rxBlockedReason(AppointmentDto a) {
  final message = a.rx?.message ?? '';
  if (message.isNotEmpty) return message;
  final who = a.patientName ?? 'this consultation';
  return a.rxDecided
      ? 'The prescription decision for $who is already recorded and cannot be changed.'
      : a.status == 'COMPLETED'
          ? 'The 24-hour prescription window for $who has closed.'
          : 'A prescription for $who can be sent once the consultation has started.';
}

/// What the page right after a video call adds to the prescription step (see
/// [CallCloseOutPage]): the other ways to close the consultation.
class RxAfterCall {
  const RxAfterCall(
      {required this.busy,
      required this.onNoRx,
      required this.onRejoin,
      required this.onLeave,
      this.nothingToClose = false,
      required this.onAlreadyDecided});

  /// One of the other ways is being recorded.
  final bool busy;
  final VoidCallback onNoRx, onRejoin;

  /// Leaves without a decision. Only offered when the server takes none: the
  /// patient never joined, so there is no consultation to close.
  final VoidCallback onLeave;

  /// The server has just refused to close it.
  final bool nothingToClose;

  /// The server turned out to hold a decision from elsewhere.
  final VoidCallback onAlreadyDecided;
}

class ScannerPage extends StatefulWidget {
  const ScannerPage(
      {super.key,
      this.initialAppointment,
      this.closeOnDispatch = false,
      this.afterCall});
  final AppointmentDto? initialAppointment;

  /// Set on the page after a video call, where the doctor sends the
  /// prescription directly (product owner, 2026-12-24). There is no patient
  /// to choose and no way out without a decision.
  final RxAfterCall? afterCall;

  /// Pops with `true` after a successful dispatch (used by the post-call
  /// close-out, which then closes too).
  final bool closeOnDispatch;
  @override
  State<ScannerPage> createState() => _ScannerState();
}

class _ScannerState extends State<ScannerPage> with WidgetsBindingObserver {
  final List<_RxPage> pages = [];
  final notes = TextEditingController();
  AppointmentDto? appointment;
  bool dispatching = false;

  /// Opened for a consultation that cannot take a prescription now; the
  /// picker shows [_ineligibleReason] instead.
  bool decidedNotice = false;
  String _ineligibleReason = '';

  /// Consultations dispatched from this screen instance.
  final Set<String> _dispatched = {};

  /// Pages of the open consultation already on the server, from an earlier
  /// visit that ended before the dispatch finished (the app was closed, or
  /// the doctor left). They are dispatched with "Finish Dispatch" instead of
  /// being photographed again (bug audit Care H2).
  int get _onServer => _before?.length ?? 0;

  /// Their ids; null until the server has said so.
  Set<String>? _before;

  /// How many pages the doctor last confirmed sending.
  int? _confirmedPages;

  /// Asks the server what is already uploaded for [a]; best effort.
  Future<void> _loadServerPages(AppointmentDto a) async {
    try {
      final stored =
          await context.read<DoctorCubit>().repo.uploadedRxPages(a.id);
      // Once a page of this visit has left, the list may contain it.
      if (mounted &&
          appointment?.id == a.id &&
          pages.every((p) => p.status == _PageStatus.pending)) {
        setState(() => _before = stored);
      }
    } catch (_) {}
  }

  void _open(AppointmentDto a) {
    appointment = a;
    _before = null;
    _confirmedPages = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_loadServerPages(a));
      unawaited(_collectPhoto(a));
    });
  }

  CameraReturn get _camera =>
      CameraReturn(context.read<DoctorCubit>().repo.api);

  /// A page photographed for [a] when Android closed the app behind the
  /// camera: it goes on to the usual review.
  Future<void> _collectPhoto(AppointmentDto a) async {
    final photos = await _camera.collect(a.id);
    if (photos.isEmpty || !mounted || appointment?.id != a.id) return;
    await _reviewAndAdd(photos);
  }

  @override
  void initState() {
    super.initState();
    final initial = widget.initialAppointment;
    if (initial != null && widget.afterCall != null) {
      // The list was last read before the call: ask again, and let the server
      // decide, instead of refusing on what it said then.
      _open(initial);
      WidgetsBinding.instance.addPostFrameCallback((_) => _readAfterCall());
    } else if (initial != null && !rxDispatchAllowed(initial)) {
      decidedNotice = true;
      _ineligibleReason = rxBlockedReason(initial);
    } else if (initial != null) {
      _open(initial);
    }
    WidgetsBinding.instance.addObserver(this);
    // The list keeps itself current: deadlines tick, and consultations that
    // finish or whose window closes come and go without a manual refresh.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) => _refresh());
  }

  Timer? _tick;

  void _refresh() {
    if (!mounted) return;
    setState(() {});
    if (widget.afterCall != null) {
      unawaited(_readAfterCall());
    } else if (appointment == null && !dispatching) {
      context.read<DoctorCubit>().loadQueue();
    }
  }

  /// Whether the server's view after the call has been read.
  bool _readSinceCall = false;

  /// The consultation as the server sees it now that the call is over. A
  /// decision recorded elsewhere closes the page: nothing is left to do here,
  /// and it could not be left otherwise.
  Future<void> _readAfterCall() async {
    if (!mounted || dispatching) return;
    final cubit = context.read<DoctorCubit>();
    await cubit.loadQueue();
    final s = cubit.state;
    if (!mounted ||
        dispatching ||
        appointment == null ||
        _dispatched.contains(appointment!.id) ||
        s.refreshing ||
        s.offline ||
        s.error != null) {
      return;
    }
    for (final a in s.queue.whereType<AppointmentDto>()) {
      if (a.id != appointment!.id) continue;
      if (a.rxDecided && !widget.afterCall!.busy) {
        widget.afterCall!.onAlreadyDecided();
        return;
      }
      setState(() {
        appointment = a;
        _readSinceCall = true;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    _tick?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // This screen's `pages` list is purely ephemeral in-memory state (never
    // persisted), so once this widget is torn down — whether by navigating
    // away or by the session ending at logout — any not-yet-uploaded page's
    // on-disk file becomes permanently unreachable PHI residue unless swept
    // here. Already-`done` pages were already cleaned up at upload-success
    // time in _uploadPage. The "pending siblings" snapshot is computed once,
    // up front, so multiple still-pending file_picker pages don't each defer
    // to one another (each seeing the others as "still pending") and cause
    // clearTemporaryFiles() to never fire.
    final remaining = pages.where((p) => p.status != _PageStatus.done).toList();
    final lastFilePickerIndex =
        remaining.lastIndexWhere((p) => p.fromFilePicker);
    for (var i = 0; i < remaining.length; i++) {
      final page = remaining[i];
      unawaited(cleanupPickedRxFile(
          path: page.file.path,
          fromFilePicker: page.fromFilePicker,
          // Only the LAST file_picker-sourced page in this batch triggers
          // the (process-wide) clearTemporaryFiles() call, so it fires
          // exactly once per dispose() even with several pending pages.
          otherFilePickerPagesPending: i != lastFilePickerIndex));
    }
    notes.dispose();
    search.dispose();
    super.dispose();
  }

  Future<void> pick(ImageSource source) => _adding(() => _pick(source));
  Future<void> pickFile() => _adding(_pickFile);

  /// A page that could not be added says why.
  Future<void> _adding(Future<void> Function() add) async {
    try {
      await add();
    } catch (e) {
      if (!mounted) return;
      final off = e is ApiException && e.code == cameraOff;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(off
                ? cameraOffText
                : 'This page could not be added. Please try again.'),
            action: off
                ? const SnackBarAction(
                    label: 'Open Settings', onPressed: openAppSettings)
                : null));
    }
  }

  Future<void> _pick(ImageSource source) async {
    final List<XFile> selected;
    if (source == ImageSource.gallery) {
      selected = await ImagePicker()
          .pickMultiImage(imageQuality: 95, maxWidth: 2000, maxHeight: 2000);
    } else {
      final one = await _camera.pick(appointment?.id ?? '', source);
      selected = one == null ? <XFile>[] : [one];
    }
    if (selected.isEmpty || !mounted) return;
    await _reviewAndAdd(selected);
  }

  Future<void> _reviewAndAdd(List<XFile> selected) async {
    final fitting = selected.take(_maxRxPages - pages.length).toList();
    final reviewed = <_RxPage>[];
    for (var i = 0; i < fitting.length; i++) {
      final page =
          await _reviewPage(fitting[i], position: i + 1, total: fitting.length);
      if (!mounted) return;
      if (page != null) reviewed.add(page);
    }
    setState(() {
      for (final page in reviewed) {
        if (pages.length < _maxRxPages) pages.add(page);
      }
    });
  }

  /// Shows a picked page so it can be turned upright before it is listed
  /// (product owner, 2026-12-23). A turned page replaces the picker's copy on
  /// disk (the upload reads the type from the bytes); a skipped page's copy
  /// is deleted.
  Future<_RxPage?> _reviewPage(XFile file,
      {bool fromFilePicker = false, int position = 1, int total = 1}) async {
    final page = _RxPage(file, fromFilePicker: fromFilePicker);
    final bytes = await File(file.path).readAsBytes();
    if (!mounted) return null;
    final photo =
        await reviewPhoto(context, bytes, position: position, total: total);
    if (photo == null) {
      unawaited(_cleanupPage(page));
      return null;
    }
    if (!identical(photo.bytes, bytes)) {
      await File(file.path).writeAsBytes(photo.bytes, flush: true);
    }
    return page;
  }

  Future<void> _pickFile() async {
    final selected = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'pdf'],
        withData: false);
    final path = selected?.files.single.path;
    if (path == null || !mounted) return;
    var page = _RxPage(XFile(path), fromFilePicker: true);
    if (!path.toLowerCase().endsWith('.pdf') && pages.length < _maxRxPages) {
      final reviewed = await _reviewPage(XFile(path), fromFilePicker: true);
      if (reviewed == null || !mounted) return;
      page = reviewed;
    }
    setState(() {
      if (pages.length < _maxRxPages) pages.add(page);
    });
  }

  Future<void> _cleanupPage(_RxPage page) => cleanupPickedRxFile(
      path: page.file.path,
      fromFilePicker: page.fromFilePicker,
      otherFilePickerPagesPending:
          pages.any((p) => p != page && p.fromFilePicker));

  Future<void> _uploadPage(_RxPage page) async {
    if (appointment == null ||
        page.status == _PageStatus.uploading ||
        page.status == _PageStatus.done) {
      return;
    }
    final appointmentId = appointment!.id;
    final doctorNotes = notes.text.trim();
    setState(() {
      page.status = _PageStatus.uploading;
      page.error = null;
      page.progress = null;
    });
    final repo = context.read<DoctorCubit>().repo;
    try {
      final bytes = await File(page.file.path).readAsBytes();
      // Base64 adds a third, and one request holds 10 MB.
      if (bytes.length > 7 * 1024 * 1024) {
        throw const ApiException(422, 'This page is larger than 7 MB.');
      }
      final stored = await repo.uploadPrescription(appointmentId,
          base64Encode(bytes), doctorNotes.isEmpty ? null : doctorNotes,
          mimeType:
              page.isPdf ? 'application/pdf' : photoType(bytes) ?? 'image/jpeg',
          onSendProgress: (sent, total) {
        if (!mounted || total <= 0) return;
        setState(() => page.progress = sent / total);
      });
      page.id = stored is Map ? textOf(stored['id']) : null;
      if (mounted) setState(() => page.status = _PageStatus.done);
      unawaited(_cleanupPage(page));
    } catch (e) {
      // Bytes have left, and it was not the server that refused the page.
      final status = e is ApiException ? e.status ?? 0 : 0;
      if (page.progress != null && (status < 400 || status >= 500)) {
        page.unsure = true;
      }
      if (mounted) {
        setState(() {
          page.status = _PageStatus.failed;
          page.error =
              e is ApiException ? e.userMessage : 'Upload failed. Retry.';
        });
      }
    }
  }

  Future<void> dispatch() async {
    if (dispatching) return;
    if (pages.isEmpty && _onServer == 0) {
      showMessage(context, 'Capture or attach a prescription page first.');
      return;
    }
    if (appointment == null) {
      showMessage(
          context, 'Select the consultation this prescription belongs to.');
      return;
    }
    // Final once sent, so it is asked and held (2026-12-24); not again when
    // the same pages are only being retried.
    final count = _onServer + pages.length;
    if (_confirmedPages != count) {
      final send = await confirmByHold(context,
          title: 'Send this prescription?',
          message:
              '${count == 1 ? '1 page goes' : '$count pages go'} to ${appointment!.patientName ?? 'the patient'}. Once sent, it is final and cannot be changed.',
          holdLabel: 'Hold to send',
          icon: Icons.send_outlined,
          cancelLabel: 'Not yet');
      if (!send || !mounted || dispatching) return;
      _confirmedPages = count;
    }
    setState(() => dispatching = true);
    final doctorCubit = context.read<DoctorCubit>();
    var sealed = false;
    try {
      if (_before == null) await _loadServerPages(appointment!);
      // Every page is attempted even if an earlier one fails — a doctor
      // must be able to see exactly which pages went through and retry
      // only the ones that didn't, not resend pages that already succeeded.
      for (final page in pages) {
        if (page.status != _PageStatus.done) await _uploadPage(page);
      }
      if (!mounted) return;
      if (pages.every((p) => p.status == _PageStatus.done)) {
        // Every page is on the server: dispatching completes a live
        // consultation as COMPLETED_WITH_RX, after which the server refuses
        // further pages. (A late Rx for an already-completed consultation
        // keeps that consultation's recorded outcome.) Completion is
        // idempotent, so "Finish dispatch" can safely retry it.
        final a = appointment!;
        if (a.status != 'COMPLETED') {
          await doctorCubit.repo.complete(a.id, 'COMPLETED_WITH_RX');
        }
        sealed = true;
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => dispatching = false);
    }
    if (sealed && mounted) {
      await _finishDispatch(doctorCubit);
    } else if (widget.afterCall != null) {
      // Perhaps refused because a decision was recorded elsewhere.
      await _readAfterCall();
    }
  }

  // ---------------------------------------------------------------------
  // Two steps on one screen: pick a consultation, then capture and dispatch
  // (redesigned for the product owner, 2026-12-24). Upload, retry, completion
  // and file clean-up above are not part of the look.
  // ---------------------------------------------------------------------

  /// The consultation highlighted in the picker before "Continue".
  String? _candidateId;

  /// The search text lives only in its field, so the box and the list still
  /// agree after coming back from the capture step.
  final search = TextEditingController();
  _RxFilter _filter = _RxFilter.all;

  /// Opened for one consultation: the back arrow leaves the screen instead
  /// of returning to the picker.
  bool get _openedForOne => widget.initialAppointment != null && !decidedNotice;

  /// Pages are uploading or the dispatch is finishing. Leaving now dropped
  /// the remaining pages, left the consultation open, and sending again
  /// later duplicated pages (bug audit Care H2), so the screen stays.
  bool get _sending =>
      dispatching || pages.any((p) => p.status == _PageStatus.uploading);

  /// Some pages are on the server but the prescription is not dispatched:
  /// the server cannot list them back, so leaving loses track of them.
  bool get _partlySent =>
      appointment != null &&
      (_onServer > 0 || pages.any((p) => p.status == _PageStatus.done));

  /// Advice travels with a page. When only "Finish Dispatch" is left, what is
  /// typed would go nowhere (edge cases 2027-01-01, EC-06).
  bool get _noPageForAdvice =>
      _onServer + pages.length > 0 &&
      pages.every((p) => p.status == _PageStatus.done);

  /// After a call the patient never joined, the server takes no decision at
  /// all, so the page can be left without one (edge cases 2027-01-01, EC-02).
  bool get _nothingToClose {
    final afterCall = widget.afterCall;
    if (afterCall == null) return false;
    return afterCall.nothingToClose || _neverStarted;
  }

  /// The server says so since the call. It is asked again every minute, and
  /// a patient who still joins changes the answer.
  bool get _neverStarted =>
      _readSinceCall &&
      const ['NOT_STARTED', 'UNAVAILABLE'].contains(appointment?.rx?.reason);

  /// Photographing for a visit that never started is work for nothing: the
  /// server takes no page for it. Pages already added stay in sight.
  bool get _nothingToSend =>
      widget.afterCall != null &&
      _neverStarted &&
      pages.isEmpty &&
      _onServer == 0;

  /// Back from the capture step: wait while sending, confirm before leaving
  /// pages that are sent but not dispatched, else leave as before.
  Future<void> _leaveCapture() async {
    if (_sending) {
      showMessage(context,
          'Sending the prescription. Stay on this screen until it finishes.');
      return;
    }
    if (_nothingToClose) return widget.afterCall!.onLeave();
    if (widget.afterCall != null) {
      showMessage(context,
          'Record the prescription decision before leaving this consultation.');
      return;
    }
    if (_partlySent) {
      final leave = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
                title: const Text('Leave without dispatching?'),
                content: const Text(
                    'Some pages are already sent, but the prescription is not '
                    'dispatched and the consultation stays open. Tap Dispatch '
                    'to finish; leaving means sending the pages again later.'),
                actions: [
                  TextButton(
                      key: const ValueKey('rx-leave-stay'),
                      onPressed: () => Navigator.pop(d, false),
                      child: const Text('Stay')),
                  TextButton(
                      key: const ValueKey('rx-leave-confirm'),
                      onPressed: () => Navigator.pop(d, true),
                      child: const Text('Leave')),
                ],
              ));
      if (leave != true || !mounted) return;
    }
    if (appointment == null || _openedForOne) {
      Navigator.pop(context);
    } else {
      _backToPicker();
    }
  }

  /// Leaves the capture step for the picker. Unsent pages are discarded (and
  /// their files removed), the same as choosing another consultation did.
  void _backToPicker() {
    if (dispatching || pages.any((p) => p.status == _PageStatus.uploading)) {
      return;
    }
    for (final page in pages.where((p) => p.status != _PageStatus.done)) {
      unawaited(_cleanupPage(page));
    }
    setState(() {
      _candidateId = appointment?.id;
      appointment = null;
      pages.clear();
      notes.clear();
    });
  }

  /// Shows the receipt and resets the screen after a successful dispatch:
  /// the consultation leaves the picker (its Rx decision is final).
  Future<void> _finishDispatch(DoctorCubit doctorCubit) async {
    final a = appointment!;
    final receipt = _RxReceipt(
        patient: a.patientName ?? 'the patient',
        pages: _onServer + pages.length,
        at: DateTime.now(),
        lateRx: a.status == 'COMPLETED',
        outcome: a.clinicalOutcome);
    setState(() {
      _dispatched.add(a.id);
      pages.clear();
      notes.clear();
      _before = null;
      // After a call the page stays as it is behind the receipt, then closes.
      if (widget.afterCall == null) appointment = null;
      _candidateId = null;
      decidedNotice = false;
    });
    unawaited(doctorCubit.loadAll());
    final another = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _RxSubmittedDialog(
            receipt: receipt, allowAnother: !widget.closeOnDispatch));
    if (!mounted) return;
    if (widget.closeOnDispatch) {
      Navigator.pop(context, true);
    } else if (another != true && Navigator.of(context).canPop()) {
      Navigator.pop(context);
    }
  }

  /// A page that says "Failed" may have reached the patient with only its
  /// answer lost. Taking it off this screen then sent the patient two pages,
  /// the wrong one included (edge cases 2027-01-01, EC-09), so the server is
  /// asked first.
  Future<void> remove(_RxPage page) async {
    if (dispatching || page.status == _PageStatus.uploading) return;
    if (page.unsure && page.status != _PageStatus.done) {
      final a = appointment!;
      setState(() {
        page.status = _PageStatus.uploading;
        page.progress = null;
        page.checking = true;
      });
      Set<String>? stored;
      try {
        stored = await context.read<DoctorCubit>().repo.uploadedRxPages(a.id);
      } catch (_) {}
      if (!mounted || !pages.contains(page)) return;
      final id = arrivedRxPage(
          before: _before,
          now: stored,
          known: pages.map((p) => p.id).whereType<String>().toSet(),
          unsure: pages
              .where((p) => p.unsure && p.status != _PageStatus.done)
              .length);
      setState(() {
        page.checking = false;
        page.status =
            id == null || id.isEmpty ? _PageStatus.failed : _PageStatus.done;
        if (id != null && id.isNotEmpty) page.id = id;
      });
      if (id == null) {
        showMessage(
            context,
            'This page may have reached the patient. Tap it to retry: the '
            'same page is never sent twice.');
        return;
      }
      if (id.isNotEmpty) {
        unawaited(_cleanupPage(page));
        await showDialog<void>(
            context: context,
            builder: (d) => AlertDialog(
                  title: const Text('This page was already sent'),
                  content: Text(
                      'It reached ${a.patientName ?? 'the patient'} before the '
                      'connection was lost, so it cannot be removed. If it is '
                      'the wrong page, add the right one and dispatch. Then '
                      'add a correction note to the prescription.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(d),
                        child: const Text('OK')),
                  ],
                ));
        return;
      }
    }
    if (page.status != _PageStatus.done) unawaited(_cleanupPage(page));
    setState(() => pages.remove(page));
  }

  Future<void> _chooseSource() async {
    final choice = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                  leading: const Icon(Icons.camera_alt_outlined),
                  title: const Text('Camera'),
                  subtitle: const Text('One photo'),
                  onTap: () => Navigator.pop(sheet, 'camera')),
              ListTile(
                  leading: const Icon(Icons.photo_library_outlined),
                  title: const Text('Gallery'),
                  subtitle: const Text('Several photos'),
                  onTap: () => Navigator.pop(sheet, 'gallery')),
              ListTile(
                  leading: const Icon(Icons.insert_drive_file_outlined),
                  title: const Text('Choose File'),
                  subtitle: const Text('JPG, PNG or PDF'),
                  onTap: () => Navigator.pop(sheet, 'file')),
              const SizedBox(height: 8),
            ])));
    switch (choice) {
      case 'camera':
        await pick(ImageSource.camera);
      case 'gallery':
        await pick(ImageSource.gallery);
      case 'file':
        await pickFile();
    }
  }

  @override
  Widget build(BuildContext c) {
    final state = c.watch<DoctorCubit>().state;
    final queue = state.queue.cast<AppointmentDto>();
    final offline = c.read<DoctorCubit>().repo.isOffline;
    final onCapture = appointment != null;
    final items = _pickerItems(queue);
    return PopScope(
        // From the capture step, back returns to the picker (unless the
        // screen was opened for this one consultation).
        canPop: widget.afterCall == null &&
            !_sending &&
            !_partlySent &&
            (!onCapture || _openedForOne),
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_leaveCapture());
        },
        child: SafeArea(
            bottom: false,
            child: Scaffold(
                body: Column(children: [
                  _RxHeader(
                      widget.afterCall != null
                          ? 'Close consultation'
                          : onCapture
                              ? 'Prescription'
                              : 'Prescriptions',
                      back: widget.afterCall == null &&
                          (onCapture || Navigator.canPop(c)),
                      actions: [
                        // Nothing here leads away before a decision.
                        if (widget.afterCall == null)
                          ..._notificationBellActions(c),
                        if (!onCapture)
                          IconButton(
                              tooltip: 'Past prescriptions',
                              onPressed: () => _openPast(c),
                              icon: Icon(Icons.history, color: c.care.navy)),
                      ]),
                  if (widget.afterCall == null) _RxProgress(onCapture ? 2 : 1),
                  Expanded(
                      child: onCapture
                          ? _captureStep(c, state.profile, offline)
                          : state.error != null && queue.isEmpty
                              ? ErrorPanel(state.error!,
                                  onRetry: c.read<DoctorCubit>().loadAll)
                              : _pickerStep(c, items,
                                  loading: state.loading && queue.isEmpty)),
                ]),
                // With nothing to choose there is nothing to continue with.
                bottomNavigationBar: onCapture
                    ? _RxPanel(child: _dispatchPanel(c))
                    : _awaiting(items) > 0
                        ? _RxPanel(child: _continueButton(items))
                        : null)));
  }

  void _openPast(BuildContext c) => Navigator.push(
      c, MaterialPageRoute(builder: (_) => const ConsultationHistoryPage()));

  // ------------------------------------------------------------- picker

  List<(AppointmentDto, _RxKind)> _pickerItems(List<AppointmentDto> queue) {
    final items = <(AppointmentDto, _RxKind)>[];
    for (final a in queue) {
      if (_dispatched.contains(a.id) && !a.rxDecided) continue;
      final kind = _rxKindOf(a);
      if (kind != null) items.add((a, kind));
    }
    // Live first (soonest), then late Rx, then locked (most recent first).
    items.sort((x, y) {
      final byKind = x.$2.index.compareTo(y.$2.index);
      if (byKind != 0) return byKind;
      final tx = x.$1.start ?? DateTime(0), ty = y.$1.start ?? DateTime(0);
      return x.$2 == _RxKind.awaiting ? tx.compareTo(ty) : ty.compareTo(tx);
    });
    return items;
  }

  /// Consultations that can take a prescription now, whatever is searched.
  int _awaiting(List<(AppointmentDto, _RxKind)> items) =>
      items.where((e) => e.$2 == _RxKind.awaiting).length;

  void _choose(AppointmentDto a) {
    // The search keyboard would cover "Continue".
    FocusScope.of(context).unfocus();
    setState(() => _candidateId = a.id);
  }

  List<(AppointmentDto, _RxKind)> _searched(
      List<(AppointmentDto, _RxKind)> all) {
    final query = search.text.trim().toLowerCase();
    return query.isEmpty
        ? all
        : all
            .where((e) =>
                (e.$1.patientName ?? '').toLowerCase().contains(query) ||
                (e.$1.number ?? '').toLowerCase().contains(query))
            .toList();
  }

  /// The cards on screen: what the search and the filter leave.
  List<(AppointmentDto, _RxKind)> _shown(List<(AppointmentDto, _RxKind)> all) =>
      _filter == _RxFilter.all
          ? _searched(all)
          : _searched(all).where((e) => e.$2 == _filter.kind).toList();

  Widget _pickerStep(BuildContext c, List<(AppointmentDto, _RxKind)> all,
      {required bool loading}) {
    final waiting = _awaiting(all);
    final searched = _searched(all), shown = _shown(all);
    int count(_RxKind k) => searched.where((e) => e.$2 == k).length;
    return ListView(
        key: const ValueKey('rx-step-picker'),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        // Without the bottom panel the list ends above the system bar.
        padding: EdgeInsets.fromLTRB(
            18, 2, 18, 18 + (waiting > 0 ? 0 : MediaQuery.paddingOf(c).bottom)),
        children: [
          Appear(key: const ValueKey('rx-banner'), child: _RxBanner(waiting)),
          // Warnings and refusals are never faded in: they show at once.
          if (decidedNotice) ...[
            const SizedBox(height: 12),
            _RxNote(
                icon: Icons.lock_outline,
                tone: _RxNoteTone.glass,
                text: _ineligibleReason),
          ],
          const SizedBox(height: 14),
          if (all.isNotEmpty || search.text.isNotEmpty) ...[
            TextField(
                key: const ValueKey('rx-search'),
                controller: search,
                onChanged: (_) => setState(() {}),
                textInputAction: TextInputAction.search,
                decoration:
                    _rxField(c, 'Search by patient name or appointment #')
                        .copyWith(
                            isDense: true,
                            prefixIcon: const Icon(Icons.search, size: 20))),
            const SizedBox(height: 12),
            Appear(
                key: const ValueKey('rx-filters'),
                index: 1,
                child: SlidingTabs(
                    labels: [
                      for (final f in _RxFilter.values)
                        '${f.label} (${f == _RxFilter.all ? searched.length : count(f.kind!)})',
                    ],
                    index: _filter.index,
                    onChanged: (i) =>
                        setState(() => _filter = _RxFilter.values[i]),
                    track: c.glass.capsule,
                    trackLine: c.glass.capsuleLine,
                    pill: c.care.primary,
                    active: Colors.white,
                    inactive: c.care.fieldText)),
            const SizedBox(height: 14),
          ],
          // Keyed by filter and consultation: a filter brings its rows in
          // again, while the minute refresh leaves them where they are.
          if (loading)
            const Skeleton(
                count: 3, height: 128, radius: 20, padding: EdgeInsets.zero)
          else if (shown.isEmpty)
            Appear(
                key: ValueKey('rx-empty-${_filter.name}'),
                index: 1,
                child: _RxEmpty(onPast: () => _openPast(c)))
          else
            for (final (i, e) in shown.indexed) ...[
              Appear(
                  key: ValueKey('${_filter.name}-${e.$1.id}'),
                  index: i + 2,
                  child: _RxConsultationTile(
                      appointment: e.$1,
                      kind: e.$2,
                      selected: _candidateId == e.$1.id,
                      api: c.read<DoctorCubit>().repo.api,
                      onTap: e.$2 == _RxKind.locked
                          ? (e.$1.clinicalOutcome == 'COMPLETED_WITH_RX'
                              ? () => addRxCorrection(c, e.$1)
                              : null)
                          : () => _choose(e.$1))),
              const SizedBox(height: 12),
            ],
          const SizedBox(height: 2),
          const Appear(
              key: ValueKey('rx-list-note'),
              index: 4,
              child: _RxNote(
                  icon: Icons.info_outline,
                  tone: _RxNoteTone.plain,
                  text:
                      'Completed consultations awaiting a prescription are shown for 24 hours. An ongoing consultation is prescribed from the consultation itself. Tap a sent prescription to add a correction note.')),
        ]);
  }

  Widget _continueButton(List<(AppointmentDto, _RxKind)> items) {
    // Only a patient the doctor can see: one hidden by the search or the
    // filter must not be opened by mistake.
    final candidate = _shown(items)
        .where((e) => e.$1.id == _candidateId && e.$2 != _RxKind.locked)
        .map((e) => e.$1)
        .firstOrNull;
    return SizedBox(
        height: 52,
        child: FilledButton(
            onPressed: candidate == null
                ? null
                : () => setState(() {
                      _open(candidate);
                      decidedNotice = false;
                    }),
            style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14))),
            child: const Row(mainAxisSize: MainAxisSize.min, children: [
              Text('Continue',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              SizedBox(width: 8),
              Icon(Icons.arrow_forward, size: 20),
            ])));
  }

  // ------------------------------------------------------------- capture

  Widget _captureStep(BuildContext c, ProfileDto? profile, bool offline) {
    final a = appointment!;
    return SingleChildScrollView(
        // Its own list: the step opens at the top, on the patient.
        key: const ValueKey('rx-step-capture'),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(18, 2, 18, 18),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.afterCall != null) ...[
            Appear(
                key: const ValueKey('rx-call-ended'),
                always: true,
                child: _RxCallEnded(nothingToClose: _nothingToClose)),
            const SizedBox(height: 12),
          ],
          if (offline) ...[
            const _RxOfflineBanner(),
            const SizedBox(height: 10),
          ],
          // Why it cannot be sent (the patient never joined), before the
          // doctor writes and photographs it.
          if (_readSinceCall && !rxDispatchAllowed(a)) ...[
            _RxNote(
                key: const ValueKey('rx-after-call-refused'),
                icon: Icons.info_outline,
                tone: _RxNoteTone.warning,
                text: rxBlockedReason(a)),
            const SizedBox(height: 10),
          ],
          // The last hour: pages that reach the server after the
          // deadline are refused, so send everything now.
          if (rxClosingSoon(a)) ...[
            _RxNote(
                icon: Icons.timer_outlined,
                tone: _RxNoteTone.warning,
                text:
                    'Less than an hour left. Send all pages now: the server refuses pages after ${_rxClock(kenyaTime(a.rx?.closesAt ?? ServerClock.now()))}.'),
            const SizedBox(height: 10),
          ],
          // Pages from an earlier visit that did not finish.
          if (_onServer > 0) ...[
            _RxNote(
                key: const ValueKey('rx-on-server'),
                icon: Icons.cloud_done_outlined,
                tone: _RxNoteTone.brand,
                text: _onServer == 1
                    ? '1 page is already sent for this consultation. Tap Finish Dispatch to send it to the patient, or add more pages.'
                    : '$_onServer pages are already sent for this consultation. Tap Finish Dispatch to send them to the patient, or add more pages.'),
            const SizedBox(height: 10),
          ],
          // Keyed: a notice above it never replays its entrance.
          GlassCard(
              key: const ValueKey('rx-sheet'),
              radius: 24,
              padding: EdgeInsets.zero,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (profile != null) ...[
                      Appear(child: _RxLetterhead(profile)),
                      Divider(
                          height: 1,
                          indent: 18,
                          endIndent: 18,
                          color: c.glass.cardLine),
                    ],
                    Appear(
                        key: const ValueKey('rx-sheet-patient'),
                        index: 1,
                        child: _RxSheetPatient(
                            appointment: a,
                            api: c.read<DoctorCubit>().repo.api,
                            onHistory: () => Navigator.push(
                                c,
                                MaterialPageRoute(
                                    builder: (_) =>
                                        HistoryPage(appointmentId: a.id))))),
                    if (!_nothingToSend) ...[
                      Divider(
                          height: 1,
                          indent: 18,
                          endIndent: 18,
                          color: c.glass.cardLine),
                      // Not animated: this part holds the prescription photos.
                      _photos(c),
                    ],
                  ])),
          const SizedBox(height: 10),
          if (widget.afterCall == null)
            const _RxNote(
                icon: Icons.warning_amber_rounded,
                tone: _RxNoteTone.amber,
                text: 'Changing consultation clears pages and notes.'),
          if (!_nothingToSend) ...[
            const SizedBox(height: 18),
            ValueListenableBuilder<TextEditingValue>(
                valueListenable: notes,
                builder: (_, value, __) => Row(children: [
                      Expanded(
                          child: Text.rich(TextSpan(
                              style:
                                  TextStyle(fontSize: 15, color: c.care.navy),
                              children: [
                            const TextSpan(
                                text: 'Advice for the Patient ',
                                style: TextStyle(fontWeight: FontWeight.w800)),
                            TextSpan(
                                text: '(Optional)',
                                style: TextStyle(color: c.care.slate)),
                          ]))),
                      const SizedBox(width: 8),
                      Text('${value.text.characters.length}/1000',
                          style:
                              TextStyle(fontSize: 12, color: c.care.textSub)),
                    ])),
            const SizedBox(height: 8),
            TextField(
                key: const ValueKey('rx-advice'),
                controller: notes,
                enabled: !dispatching && !_noPageForAdvice,
                minLines: 3,
                maxLines: 5,
                maxLength: 1000,
                style: const TextStyle(fontSize: 13.5, height: 1.4),
                decoration:
                    _rxField(c, 'e.g. Take after meals with warm water…')
                        .copyWith(counterText: '')),
            if (_noPageForAdvice) ...[
              const SizedBox(height: 8),
              const _RxNote(
                  icon: Icons.info_outline,
                  tone: _RxNoteTone.neutral,
                  text:
                      'Advice goes with a page, and all pages are sent. To say more, finish the dispatch and then add a correction note.'),
            ],
          ],
        ]));
  }

  /// The pages of the prescription, and the camera, gallery and file ways to
  /// add one.
  Widget _photos(BuildContext c) {
    final doneCount = pages.where((p) => p.status == _PageStatus.done).length;
    final failedCount =
        pages.where((p) => p.status == _PageStatus.failed).length;
    final full = dispatching || pages.length >= _maxRxPages;
    const side = EdgeInsets.symmetric(horizontal: 18);
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
              padding: side,
              // Two lines when the text is large.
              child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 2,
                  children: [
                    Text('Prescription photos',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: c.care.navy)),
                    Text.rich(TextSpan(
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: c.care.fieldText),
                        children: [
                          TextSpan(text: '${pages.length}/$_maxRxPages pages'),
                          if (failedCount > 0)
                            TextSpan(
                                text: ' · $failedCount failed',
                                style: TextStyle(color: c.care.danger))
                          else if (doneCount > 0)
                            TextSpan(text: ' · $doneCount sent'),
                        ])),
                  ])),
          const SizedBox(height: 4),
          Padding(
              padding: side,
              child: Row(children: [
                Icon(Icons.info_outline, size: 15, color: c.care.slate),
                const SizedBox(width: 5),
                Expanded(
                    child: Text('Handwritten Rx only',
                        style: TextStyle(fontSize: 12, color: c.care.slate))),
              ])),
          const SizedBox(height: 14),
          if (pages.isEmpty)
            Padding(
                padding: side,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _RxCameraArea(
                          onTap: full ? null : () => pick(ImageSource.camera)),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(
                            child: _RxCapsuleButton(
                                Icons.photo_library_outlined, 'Gallery',
                                onTap: full
                                    ? null
                                    : () => pick(ImageSource.gallery))),
                        const SizedBox(width: 10),
                        Expanded(
                            child: _RxCapsuleButton(
                                Icons.insert_drive_file_outlined, 'Choose File',
                                onTap: full ? null : pickFile)),
                      ]),
                    ]))
          else
            _RxPageStrip([
              for (final (i, page) in pages.indexed)
                _RxPageSlot(
                    key: ObjectKey(page),
                    page: page,
                    index: i,
                    onRetry: () => _uploadPage(page),
                    onRemove: () => remove(page)),
              if (pages.length < _maxRxPages)
                _RxAddPageTile(
                    index: pages.length, onTap: full ? null : _chooseSource),
            ]),
          // Why a page failed, so that retrying is not a guess.
          for (final (i, page) in pages.indexed)
            if (page.status == _PageStatus.failed && page.error != null)
              Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
                  child: Text('Page ${i + 1}: ${page.error}',
                      style: TextStyle(
                          fontSize: 12.5,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                          color: c.care.danger))),
        ]));
  }

  Widget _dispatchPanel(BuildContext c) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_nothingToSend) ...[
              _dispatchButton(),
              const SizedBox(height: 8),
            ],
            if (widget.afterCall case final afterCall?)
              ..._afterCallActions(c, afterCall)
            else
              Text(
                  pages.any((p) => p.status == _PageStatus.failed)
                      ? _failedOnly
                      : 'Unsent photos are removed from this device when you leave this screen.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12, height: 1.35, color: c.care.textSub)),
          ]);

  static const _failedOnly =
      'Only failed pages will be resent. Already-sent pages will not be sent again.';

  /// The other ways to close the consultation, under the dispatch button.
  List<Widget> _afterCallActions(BuildContext c, RxAfterCall afterCall) {
    final wait = _sending || afterCall.busy;
    return [
      if (pages.any((p) => p.status == _PageStatus.failed)) ...[
        Text(_failedOnly,
            textAlign: TextAlign.center,
            style:
                TextStyle(fontSize: 12, height: 1.35, color: c.care.textSub)),
        const SizedBox(height: 8),
      ],
      OutlinedButton.icon(
          onPressed: wait
              ? null
              : _nothingToClose
                  ? afterCall.onLeave
                  : () => _noRxAfterCall(afterCall),
          style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              foregroundColor: c.care.primaryInk,
              side: BorderSide(color: c.glass.selectedLine),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14))),
          icon: afterCall.busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(
                  _nothingToClose
                      ? Icons.logout
                      : Icons.do_not_disturb_alt_outlined,
                  size: 20),
          label: Text(_nothingToClose
              ? 'Leave: the patient did not join'
              : 'No prescription needed')),
      TextButton.icon(
          onPressed: wait ? null : () => _rejoinAfterCall(afterCall),
          icon: const Icon(Icons.videocam_outlined, size: 20),
          label: const Text('Call dropped? Rejoin call')),
    ];
  }

  /// Photos already added mean a prescription was meant: never thrown away
  /// by a slip on the button below.
  void _noRxAfterCall(RxAfterCall afterCall) {
    if (pages.isEmpty && _onServer == 0) {
      afterCall.onNoRx();
    } else {
      showMessage(
          context,
          _partlySent
              ? 'Pages of a prescription are already sent. Finish dispatching it.'
              : 'You added prescription photos. Dispatch them, or remove them first.');
    }
  }

  Future<void> _rejoinAfterCall(RxAfterCall afterCall) async {
    if (pages.any((p) => p.status != _PageStatus.done)) {
      final rejoin = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
                  title: const Text('Rejoin the call?'),
                  content: const Text(
                      'The photos you added here are not sent yet and will be '
                      'removed. You can take them again after the call.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(d, false),
                        child: const Text('Stay')),
                    TextButton(
                        key: const ValueKey('rx-rejoin-confirm'),
                        onPressed: () => Navigator.pop(d, true),
                        child: const Text('Rejoin')),
                  ]));
      if (rejoin != true || !mounted) return;
    }
    afterCall.onRejoin();
  }

  Widget _dispatchButton() {
    final failedCount =
        pages.where((p) => p.status == _PageStatus.failed).length;
    final allDone = pages.isEmpty
        ? _onServer > 0
        : pages.every((p) => p.status == _PageStatus.done);
    // allDone means every page is stored but completion did not go through
    // yet (the screen resets on success).
    final (IconData icon, String label) = allDone
        ? (Icons.task_alt, 'Finish Dispatch')
        : failedCount > 0
            ? (Icons.refresh, 'Retry Failed Pages')
            : (Icons.send_outlined, 'Dispatch Prescription to Patient');
    return SizedBox(
        height: 52,
        child: FilledButton(
            onPressed: dispatching ? null : dispatch,
            style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14))),
            child: dispatching
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 20),
                    const SizedBox(width: 10),
                    // Shrinks rather than cutting the label off.
                    Flexible(
                        child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(label,
                                style: const TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800)))),
                  ])));
  }
}

/// Where a completed consultation stands for Smart Rx (product owner,
/// 2026-11-24: the list shows completed consultations only; an ongoing one is
/// prescribed from the consultation itself).
enum _RxKind { awaiting, locked }

/// `awaiting`: completed in the last 24 hours, no decision yet; `locked`:
/// the decision is recorded (last 48 hours, greyed out); `null`: not shown.
@visibleForTesting
String? rxKindName(AppointmentDto a, [DateTime? now]) =>
    _rxKindOf(a, now)?.name;

_RxKind? _rxKindOf(AppointmentDto a, [DateTime? now]) {
  final at = now ?? ServerClock.now();
  if (rxWindowOpen(a, now)) return _RxKind.awaiting;
  if (a.rxDecided) {
    final ended = DateTime.tryParse(a.completedAt ?? '') ?? a.end;
    if (ended != null &&
        at.toUtc().difference(ended.toUtc()) < const Duration(hours: 48)) {
      return _RxKind.locked;
    }
  }
  return null;
}

enum _RxFilter {
  all('All', null),
  awaiting('Awaiting Rx', _RxKind.awaiting),
  locked('Locked', _RxKind.locked);

  const _RxFilter(this.label, this.kind);
  final String label;
  final _RxKind? kind;
}

const _rxPurple = Color(0xFF6D28D9);
const _rxPurpleLight = Color(0xFFEDE9FE);
const _rxGreenSoft = Color(0xFFE7F5EE);

/// Dark counterparts of this file's own colours (light values unchanged).
extension on CareColors {
  Color get rxPurpleLight => pick(_rxPurpleLight, CareDark.purpleContainer);
  Color get rxGreenSoft => pick(_rxGreenSoft, CareDark.highlightSoft);
}

String _rxInitials(String? name) {
  final parts = (name ?? '')
      .trim()
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty && p.toLowerCase() != 'dr.')
      .toList();
  if (parts.isEmpty) return '?';
  return (parts.first[0] + (parts.length > 1 ? parts.last[0] : ''))
      .toUpperCase();
}

const _rxMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec'
];

String _rxClock(DateTime t) {
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '${h.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} '
      '${t.hour < 12 ? 'AM' : 'PM'}';
}

/// "Today, 10:30 AM", "Yesterday, 04:15 PM" or "8 Nov, 09:00 AM", in Nairobi
/// time.
@visibleForTesting
String rxWhen(DateTime? instant, {DateTime? now}) {
  if (instant == null) return '';
  final t = kenyaTime(instant);
  final n = kenyaTime(now ?? DateTime.now());
  final day = DateTime(t.year, t.month, t.day);
  final today = DateTime(n.year, n.month, n.day);
  final diff = today.difference(day).inDays;
  final prefix = diff == 0
      ? 'Today'
      : diff == 1
          ? 'Yesterday'
          : '${t.day} ${_rxMonths[t.month - 1]}';
  return '$prefix, ${_rxClock(t)}';
}

String _rxDate(DateTime instant) {
  final t = kenyaTime(instant);
  return '${t.day} ${_rxMonths[t.month - 1]} ${t.year}';
}

/// Title bar with the same look as the other Doctor pages.
class _RxHeader extends StatelessWidget {
  const _RxHeader(this.title, {required this.back, required this.actions});
  final String title;
  final bool back;
  final List<Widget> actions;
  @override
  Widget build(BuildContext c) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 10, 6),
      child: Row(children: [
        if (back)
          IconButton(
              tooltip: 'Back',
              onPressed: () => Navigator.of(c).maybePop(),
              icon: Icon(Icons.arrow_back, color: c.care.navy))
        else
          const SizedBox(width: 14, height: 48),
        const SizedBox(width: 6),
        // Shrinks rather than breaking the word at large text sizes.
        Expanded(
            child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(title,
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: c.care.navy)))),
        ...actions,
      ]));
}

/// Top of the page after a video call.
class _RxCallEnded extends StatelessWidget {
  const _RxCallEnded({required this.nothingToClose});
  final bool nothingToClose;
  @override
  Widget build(BuildContext c) => GlassCard(
      hero: true,
      radius: 24,
      padding: const EdgeInsets.all(16),
      child: Row(children: [
        GlassIconTile(Icons.call_end, color: c.care.primaryInk),
        const SizedBox(width: 14),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Video call ended',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: c.care.navy)),
          const SizedBox(height: 3),
          Text(
              nothingToClose
                  ? 'The patient did not join, so there is nothing to record. You can rejoin the call or leave.'
                  : 'Send the prescription here, or record that none is needed, before you continue.',
              style:
                  TextStyle(fontSize: 13.5, height: 1.4, color: c.care.slate)),
        ])),
      ]));
}

/// Which of the two steps is open.
class _RxProgress extends StatelessWidget {
  const _RxProgress(this.step);
  final int step;
  @override
  Widget build(BuildContext c) {
    Widget bar(bool filled) => Expanded(
        child: AnimatedContainer(
            duration: Duration(milliseconds: motionOff(c) ? 0 : 240),
            curve: Curves.easeOutCubic,
            height: 5,
            decoration: BoxDecoration(
                color: filled ? c.care.primary : c.glass.capsule,
                borderRadius: BorderRadius.circular(3),
                border: Border.all(
                    color: filled ? c.care.primary : c.glass.capsuleLine))));
    return Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [bar(true), const SizedBox(width: 6), bar(step == 2)]),
          const SizedBox(height: 7),
          Text(
              step == 1
                  ? 'Step 1 of 2 • Choose the patient'
                  : 'Step 2 of 2 • Add the prescription photos',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: c.care.textSub)),
        ]));
  }
}

/// What this screen does, and how many consultations still wait for it.
class _RxBanner extends StatelessWidget {
  const _RxBanner(this.waiting);
  final int waiting;
  @override
  Widget build(BuildContext c) => Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          // Deep greens behind white text: the same in both themes.
          gradient: const LinearGradient(
              colors: [Color(0xFF064E3B), Color(0xFF047857)]),
          borderRadius: BorderRadius.circular(24)),
      child: Stack(children: [
        // Centred on the count, so the number sits in the ring's opening.
        const Positioned(
            right: -62,
            top: 0,
            bottom: 0,
            width: 200,
            child: OverflowBox(
                minHeight: 200,
                maxHeight: 200,
                child: CustomPaint(
                    painter: KenyanRingPainter(Color(0x24FFFFFF))))),
        Padding(
            padding: const EdgeInsets.all(18),
            child: Row(children: [
              const Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text('Send a prescription',
                            style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                                color: Colors.white))),
                    SizedBox(height: 6),
                    Text(
                        'Photograph your handwritten prescription pages and dispatch them to the patient after the consultation.',
                        style: TextStyle(
                            fontSize: 13.5, height: 1.4, color: Colors.white)),
                  ])),
              if (waiting > 0) ...[
                const SizedBox(width: 14),
                // The count is large already; the text keeps the room.
                MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.3,
                    child: MergeSemantics(
                        child: Column(children: [
                      RollingNumber(waiting,
                          style: const TextStyle(
                              fontSize: 32,
                              height: 1.1,
                              fontWeight: FontWeight.w800,
                              color: Colors.white)),
                      const Text('waiting',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Colors.white)),
                    ]))),
              ],
            ])),
      ]));
}

class _RxEmpty extends StatelessWidget {
  const _RxEmpty({required this.onPast});
  final VoidCallback onPast;
  @override
  Widget build(BuildContext c) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(children: [
        GlassIconTile(Icons.description_outlined, color: c.care.primaryInk),
        const SizedBox(height: 14),
        Text('No consultations here.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: c.care.slate)),
        const SizedBox(height: 6),
        TextButton.icon(
            onPressed: onPast,
            icon: const Icon(Icons.history, size: 18),
            label: const Text('Past prescriptions')),
      ]));
}

/// The glass panel at the bottom with the main button of the step.
class _RxPanel extends StatelessWidget {
  const _RxPanel({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext c) => Container(
      width: double.infinity,
      decoration: BoxDecoration(
          color: c.glass.nav,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: c.glass.navLine))),
      child: SafeArea(
          top: false,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
              child: child)));
}

/// The solid text field of both steps.
InputDecoration _rxField(BuildContext c, String hint) {
  OutlineInputBorder line(Color color, [double width = 1]) =>
      OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: color, width: width));
  return InputDecoration(
      hintText: hint,
      filled: true,
      fillColor: c.care.surface,
      border: line(c.care.border),
      enabledBorder: line(c.care.border),
      focusedBorder: line(c.care.primaryInk, 1.5));
}

/// `neutral` is solid, for the dialog; `glass` is its version on the page.
/// `amber` and `plain` are text without a box.
enum _RxNoteTone { brand, warning, neutral, glass, amber, plain }

class _RxNote extends StatelessWidget {
  const _RxNote(
      {super.key, required this.icon, required this.text, required this.tone});
  final IconData icon;
  final String text;
  final _RxNoteTone tone;
  @override
  Widget build(BuildContext c) {
    final amber = c.care.pick(const Color(0xFF92400E), CareDark.onWarning);
    final (Color bg, Color fg, Color ink) = switch (tone) {
      _RxNoteTone.brand => (
          c.glass.selected,
          c.care.primaryDark,
          c.care.fieldText
        ),
      _RxNoteTone.warning => (
          c.care.warningLight,
          c.care.pick(const Color(0xFFB45309), CareDark.onWarning),
          c.care.fieldText
        ),
      _RxNoteTone.neutral => (
          c.care.surfaceSubtle,
          c.care.slate,
          c.care.fieldText
        ),
      _RxNoteTone.glass => (c.glass.capsule, c.care.slate, c.care.fieldText),
      _RxNoteTone.amber => (Colors.transparent, amber, amber),
      _RxNoteTone.plain => (Colors.transparent, c.care.textSub, c.care.textSub),
    };
    final bare = tone == _RxNoteTone.amber || tone == _RxNoteTone.plain;
    return Container(
        padding: EdgeInsets.symmetric(
            horizontal: bare ? 4 : 12, vertical: bare ? 2 : 10),
        decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: tone == _RxNoteTone.glass
                ? Border.all(color: c.glass.capsuleLine)
                : null),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: bare ? 16 : 18, color: fg),
          SizedBox(width: bare ? 8 : 10),
          Expanded(
              child: Text(text,
                  style: TextStyle(fontSize: 12.5, height: 1.4, color: ink))),
        ]));
  }
}

class _RxChip extends StatelessWidget {
  const _RxChip(this.label, this.fg, this.bg);
  final String label;
  final Color fg, bg;
  @override
  Widget build(BuildContext c) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration:
          BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Text(label,
          style:
              TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)));
}

class _RxAvatar extends StatelessWidget {
  const _RxAvatar(
      {required this.appointment, required this.api, required this.size});
  final AppointmentDto appointment;
  final ApiClient api;
  final double size;
  @override
  Widget build(BuildContext c) => PersonPhoto(
      api: api,
      path: appointmentCounterpartPhotoPath(appointment.id),
      size: size,
      fallback: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration:
              BoxDecoration(color: c.glass.selected, shape: BoxShape.circle),
          child: Text(_rxInitials(appointment.patientName),
              style: TextStyle(
                  fontSize: size * .34,
                  fontWeight: FontWeight.w800,
                  color: c.care.primaryDark))));
}

/// An empty circle that fills with a tick when its card is chosen.
class _RxPickMark extends StatelessWidget {
  const _RxPickMark(this.picked);
  final bool picked;
  @override
  Widget build(BuildContext c) => AnimatedContainer(
      duration: Duration(milliseconds: motionOff(c) ? 0 : 180),
      curve: Curves.easeOutCubic,
      width: 26,
      height: 26,
      decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: c.care.primary.withValues(alpha: picked ? 1 : 0),
          border: Border.all(
              color: picked ? c.care.primary : c.care.textSub, width: 1.6)),
      child: picked
          ? const Icon(Icons.check, size: 17, color: Colors.white)
          : null);
}

/// One completed consultation: who and how on top; when, and where its
/// prescription stands, below.
class _RxConsultationTile extends StatelessWidget {
  const _RxConsultationTile(
      {required this.appointment,
      required this.kind,
      required this.selected,
      required this.api,
      required this.onTap});
  final AppointmentDto appointment;
  final _RxKind kind;
  final bool selected;
  final ApiClient api;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext c) {
    final a = appointment;
    final locked = kind == _RxKind.locked;
    final picked = selected && !locked;
    final sent = a.clinicalOutcome == 'COMPLETED_WITH_RX';
    final hours = rxHoursLeft(a);
    return Semantics(
        selected: locked ? null : picked,
        child: GlassCard(
            radius: 20,
            padding: EdgeInsets.zero,
            // Greyed out, not faded: the text must still read.
            tint: locked ? c.care.slate.withValues(alpha: .06) : null,
            onTap: onTap,
            child: AnimatedContainer(
                duration: Duration(milliseconds: motionOff(c) ? 0 : 180),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                // Drawn over the card, so choosing it never changes its size.
                foregroundDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: c.care.primary.withValues(alpha: picked ? 1 : 0),
                        width: 2)),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        _RxAvatar(appointment: a, api: api, size: 50),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(a.patientName ?? 'Patient',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 16.5,
                                      height: 1.25,
                                      fontWeight: FontWeight.w800,
                                      color:
                                          locked ? c.care.slate : c.care.navy)),
                              const SizedBox(height: 3),
                              Text(_rxModality(a),
                                  style: TextStyle(
                                      fontSize: 13.5, color: c.care.slate)),
                            ])),
                        const SizedBox(width: 10),
                        if (locked)
                          Icon(Icons.lock_outline,
                              size: 22, color: c.care.slate)
                        else
                          _RxPickMark(picked),
                      ]),
                      const SizedBox(height: 12),
                      Divider(height: 1, color: c.glass.cardLine),
                      const SizedBox(height: 10),
                      // Two lines when the text is large.
                      Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 12,
                          runSpacing: 8,
                          children: [
                            Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(
                                  a.isChat
                                      ? Icons.chat_bubble_outline
                                      : Icons.videocam_outlined,
                                  size: 18,
                                  color: locked
                                      ? c.care.slate
                                      : c.care.primaryInk),
                              const SizedBox(width: 7),
                              Flexible(
                                  child: Text(rxWhen(a.start),
                                      style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: c.care.fieldText))),
                            ]),
                            if (!locked)
                              Wrap(spacing: 6, runSpacing: 6, children: [
                                _RxChip(
                                    'Completed',
                                    c.care.slate,
                                    c.care.pick(const Color(0xFFDCE6E1),
                                        CareDark.border)),
                                if (hours != null)
                                  _RxChip(
                                      hours <= 1
                                          ? '< 1 h left'
                                          : '$hours h left',
                                      c.care.pick(_rxPurple, CareDark.onPurple),
                                      c.care.rxPurpleLight),
                              ]),
                          ]),
                      if (locked) ...[
                        const SizedBox(height: 8),
                        Row(children: [
                          if (sent) ...[
                            Icon(Icons.edit_note,
                                size: 20, color: c.care.primaryInk),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                              child: Text(
                                  sent
                                      ? 'Sent. Tap to add a correction note.'
                                      : 'Already recorded and cannot be changed.',
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: sent
                                          ? FontWeight.w700
                                          : FontWeight.w400,
                                      color: sent
                                          ? c.care.primaryInk
                                          : c.care.slate))),
                        ]),
                      ],
                    ]))));
  }
}

String _rxModality(AppointmentDto a) =>
    a.isChat ? 'Chat Consultation' : 'Video Consultation';

class _RxOfflineBanner extends StatelessWidget {
  const _RxOfflineBanner();
  @override
  Widget build(BuildContext c) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
          color: c.care.roseLight, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Icon(Icons.wifi_off, color: c.care.danger, size: 22),
        const SizedBox(width: 10),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('NOT SENT — internet connection required.',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: c.care.danger)),
          const SizedBox(height: 2),
          Text(
              "You're offline. Connect to the internet and retry failed pages.",
              style: TextStyle(fontSize: 12, color: c.care.fieldText)),
        ])),
      ]));
}

/// The top of the prescription sheet: who prescribes.
class _RxLetterhead extends StatelessWidget {
  const _RxLetterhead(this.profile);
  final ProfileDto profile;
  @override
  Widget build(BuildContext c) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Row(children: [
        // Drawn as text: the app font has no "℞" glyph.
        Text('Rx',
            style: TextStyle(
                fontSize: 26,
                height: 1,
                fontWeight: FontWeight.w800,
                color: c.care.primaryInk)),
        const SizedBox(width: 14),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(profile.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: c.care.navy)),
          Text('KMPDC Reg. No. ${profile.license}',
              style: TextStyle(fontSize: 12.5, color: c.care.fieldText)),
        ])),
      ]));
}

/// The second part of the sheet: who it is for.
class _RxSheetPatient extends StatelessWidget {
  const _RxSheetPatient(
      {required this.appointment, required this.api, required this.onHistory});
  final AppointmentDto appointment;
  final ApiClient api;
  final VoidCallback onHistory;
  @override
  Widget build(BuildContext c) {
    final a = appointment;
    final number = a.number ?? (a.id.length > 8 ? a.id.substring(0, 8) : a.id);
    final when = rxWhen(a.start);
    final quiet = TextStyle(fontSize: 13, height: 1.35, color: c.care.slate);
    return Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            _RxAvatar(appointment: a, api: api, size: 48),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(a.patientName ?? 'Patient',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 16.5,
                          height: 1.25,
                          fontWeight: FontWeight.w800,
                          color: c.care.navy)),
                  const SizedBox(height: 2),
                  Text('Appointment #$number', style: quiet),
                  Text(
                      when.isEmpty
                          ? _rxModality(a)
                          : '${_rxModality(a)} • $when',
                      style: quiet),
                ])),
          ]),
          const SizedBox(height: 12),
          _RxCapsuleButton(Icons.folder_open_outlined, 'Patient Case History',
              onTap: onHistory),
        ]));
  }
}

/// A small button of see-through glass. Without [onTap] it is faded.
class _RxCapsuleButton extends StatelessWidget {
  const _RxCapsuleButton(this.icon, this.label, {required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext c) {
    final on = onTap != null;
    final ink = c.care.primaryInk;
    return Semantics(
        container: true,
        button: true,
        enabled: on,
        child: Opacity(
            opacity: on ? 1 : .5,
            child: Pressable(
                enabled: on,
                child: Material(
                    color: c.glass.capsule,
                    clipBehavior: Clip.antiAlias,
                    shape: StadiumBorder(
                        side: BorderSide(color: c.glass.capsuleLine)),
                    child: InkWell(
                        onTap: onTap,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 16),
                                child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(icon, size: 19, color: ink),
                                      const SizedBox(width: 8),
                                      Flexible(
                                          child: FittedBox(
                                              fit: BoxFit.scaleDown,
                                              child: Text(label,
                                                  style: TextStyle(
                                                      fontSize: 13.5,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: ink)))),
                                    ]))))))));
  }
}

/// The size of a page's thumbnail and of the tile that adds one.
const _rxPageSize = Size(104, 138);

/// Sharp in its tile, also when a wide photo is cut to fill it.
int _rxPagePixels(BuildContext c) =>
    (_rxPageSize.height * MediaQuery.devicePixelRatioOf(c) * 2).ceil();

/// An empty place for a photo: see-through, with a dashed edge.
class _RxDashedArea extends StatelessWidget {
  const _RxDashedArea(
      {required this.radius, required this.onTap, required this.child});
  final double radius;
  final VoidCallback? onTap;
  final Widget child;
  @override
  Widget build(BuildContext c) {
    final on = onTap != null;
    return Semantics(
        container: true,
        button: true,
        enabled: on,
        child: Opacity(
            opacity: on ? 1 : .5,
            child: Pressable(
                enabled: on,
                child: Material(
                    color: c.glass.capsule,
                    borderRadius: BorderRadius.circular(radius),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                        onTap: onTap,
                        child: CustomPaint(
                            foregroundPainter:
                                _RxDashPainter(c.glass.selectedLine, radius),
                            child: child))))));
  }
}

class _RxDashPainter extends CustomPainter {
  const _RxDashPainter(this.color, this.radius);
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final edge = Path()
      ..addRRect(RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(1), Radius.circular(radius - 1)));
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final part in edge.computeMetrics()) {
      for (var at = 0.0; at < part.length; at += 11) {
        canvas.drawPath(part.extractPath(at, at + 6), line);
      }
    }
  }

  @override
  bool shouldRepaint(_RxDashPainter old) =>
      old.color != color || old.radius != radius;
}

/// Before the first page: the whole area opens the camera.
class _RxCameraArea extends StatelessWidget {
  const _RxCameraArea({required this.onTap});
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext c) => _RxDashedArea(
      radius: 18,
      onTap: onTap,
      child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 150),
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    GlassIconTile(Icons.camera_alt_outlined,
                        color: c.care.primaryInk),
                    const SizedBox(height: 10),
                    Text('Take a photo of the prescription',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: c.care.navy)),
                  ]))));
}

/// The pages side by side, then the tile that adds one. A page just added is
/// brought into view (without motion: these are the prescription photos).
class _RxPageStrip extends StatefulWidget {
  const _RxPageStrip(this.tiles);
  final List<Widget> tiles;
  @override
  State<_RxPageStrip> createState() => _RxPageStripState();
}

class _RxPageStripState extends State<_RxPageStrip> {
  final scroll = ScrollController();

  @override
  void didUpdateWidget(_RxPageStrip old) {
    super.didUpdateWidget(old);
    if (widget.tiles.length <= old.tiles.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => SingleChildScrollView(
      controller: scroll,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      // Limited so that each word under a page stays whole.
      child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: widget.tiles)));
}

class _RxPageSlot extends StatelessWidget {
  const _RxPageSlot(
      {super.key,
      required this.page,
      required this.index,
      required this.onRetry,
      required this.onRemove});
  final _RxPage page;
  final int index;
  final VoidCallback onRetry, onRemove;
  @override
  Widget build(BuildContext c) {
    final (Color border, Color label, String text) = switch (page.status) {
      _PageStatus.done => (c.care.primaryInk, c.care.fieldText, 'Sent'),
      _PageStatus.uploading => (
          c.care.info,
          c.care.info,
          page.checking ? 'Checking…' : 'Uploading…'
        ),
      _PageStatus.failed => (
          c.care.danger,
          c.care.danger,
          'Failed\nTap to retry'
        ),
      _PageStatus.pending => (c.care.border, c.care.info, 'Pending…'),
    };
    final Widget badge = switch (page.status) {
      _PageStatus.done =>
        Icon(Icons.check_circle, color: c.care.primaryInk, size: 22),
      _PageStatus.failed => Icon(Icons.error, color: c.care.danger, size: 22),
      _PageStatus.pending => Icon(Icons.schedule, color: c.care.info, size: 22),
      _PageStatus.uploading => SizedBox(
          width: 34,
          height: 34,
          child: Stack(alignment: Alignment.center, children: [
            CircularProgressIndicator(
                strokeWidth: 3,
                // Real byte progress once known; indeterminate before.
                value: page.progress,
                color: c.care.info,
                backgroundColor: c.care.surface),
            if (page.progress != null)
              Text('${(page.progress! * 100).round()}%',
                  style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      color: c.care.info)),
          ])),
    };
    final failed = page.status == _PageStatus.failed;
    return GestureDetector(
        onTap: failed ? onRetry : null,
        child: SizedBox(
            width: _rxPageSize.width,
            child: Column(children: [
              SizedBox.fromSize(
                  size: _rxPageSize,
                  child: Stack(children: [
                    Positioned.fill(
                        child: Container(
                            decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: border, width: 1.6)),
                            clipBehavior: Clip.antiAlias,
                            child: Stack(fit: StackFit.expand, children: [
                              page.isPdf
                                  ? ColoredBox(
                                      color: c.care.surfaceSubtle,
                                      child: Icon(Icons.picture_as_pdf,
                                          size: 34, color: c.care.muted))
                                  : Image(
                                      // Twenty photographed pages opened
                                      // whole would take over 200 MB.
                                      image: ResizeImage(
                                          FileImage(File(page.file.path)),
                                          width: _rxPagePixels(c),
                                          height: _rxPagePixels(c),
                                          policy: ResizeImagePolicy.fit),
                                      fit: BoxFit.cover,
                                      // A sent page's file is deleted right
                                      // after upload (PHI clean-up); show a
                                      // plain tile.
                                      errorBuilder: (_, __, ___) => ColoredBox(
                                          color: c.care.surfaceSubtle)),
                              if (failed)
                                ColoredBox(
                                    color:
                                        c.care.danger.withValues(alpha: .18)),
                            ]))),
                    // In the corner, clear of most of the handwriting.
                    Positioned(
                        left: 7,
                        bottom: 7,
                        child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                                color: c.care.surface, shape: BoxShape.circle),
                            child: badge)),
                    if (page.status == _PageStatus.pending || failed)
                      Positioned(
                          right: 0,
                          top: 0,
                          child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: onRemove,
                              child: SizedBox.square(
                                  dimension: 48,
                                  child: Align(
                                      alignment: Alignment.topRight,
                                      child: Container(
                                          margin: const EdgeInsets.all(7),
                                          padding: const EdgeInsets.all(4),
                                          decoration: BoxDecoration(
                                              color: c.care.navy,
                                              shape: BoxShape.circle),
                                          child: Icon(Icons.close,
                                              size: 16,
                                              // Inverse badge: the circle
                                              // turns light in dark mode.
                                              color: c.care.pick(
                                                  Colors.white, CareDark.bg),
                                              semanticLabel:
                                                  'Remove page ${index + 1}')))))),
                  ])),
              const SizedBox(height: 6),
              Text('${index + 1}',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: c.care.navy)),
              Text(text,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11, height: 1.25, color: label)),
            ])));
  }
}

class _RxAddPageTile extends StatelessWidget {
  const _RxAddPageTile({required this.index, required this.onTap});
  final int index;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext c) => _RxDashedArea(
      radius: 14,
      onTap: onTap,
      child: SizedBox.fromSize(
          size: _rxPageSize,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.add_circle_outline,
                size: 28,
                color: c.care.primaryInk,
                semanticLabel: 'Add page ${index + 1}'),
            const SizedBox(height: 6),
            Text('Add page',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: c.care.primaryInk)),
          ])));
}

/// Test-only: the page tiles in each state, for screenshots (statuses:
/// pending, uploading, done, failed; null = the tile that adds a page).
@visibleForTesting
Widget rxPageSlotsPreview(List<String?> statuses, {double? progress}) {
  final slots = <Widget>[];
  for (var i = 0; i < statuses.length; i++) {
    final status = statuses[i];
    if (status == null) {
      slots.add(_RxAddPageTile(index: i, onTap: () {}));
      continue;
    }
    final page = _RxPage(XFile('preview-$i.jpg'))
      ..status = _PageStatus.values.byName(status)
      ..progress = status == 'uploading' ? progress : null;
    slots.add(
        _RxPageSlot(page: page, index: i, onRetry: () {}, onRemove: () {}));
  }
  return Wrap(spacing: 10, runSpacing: 14, children: slots);
}

/// Test-only: the "Prescription Submitted!" summary, for screenshots.
@visibleForTesting
Widget rxSubmittedPreview(
        {required String patient,
        required int pages,
        required DateTime at,
        bool lateRx = false,
        String? outcome}) =>
    _RxSubmittedDialog(
        receipt: _RxReceipt(
            patient: patient,
            pages: pages,
            at: at,
            lateRx: lateRx,
            outcome: outcome),
        allowAnother: true);

class _RxReceipt {
  const _RxReceipt(
      {required this.patient,
      required this.pages,
      required this.at,
      required this.lateRx,
      required this.outcome});
  final String patient;
  final int pages;
  final DateTime at;

  /// A late Rx for an already-completed consultation keeps its outcome.
  final bool lateRx;
  final String? outcome;
}

class _RxSubmittedDialog extends StatelessWidget {
  const _RxSubmittedDialog({required this.receipt, required this.allowAnother});
  final _RxReceipt receipt;
  final bool allowAnother;
  @override
  Widget build(BuildContext c) {
    final status = !receipt.lateRx
        ? 'Completed with prescription'
        : switch (receipt.outcome) {
            'REFERRED' => 'Referred · prescription added',
            'ESCALATED' => 'Escalated · prescription added',
            _ => 'Completed · prescription added',
          };
    // The value moves under its label when the text is large.
    final stacked = MediaQuery.textScalerOf(c).scale(1) > 1.3;
    Widget row(IconData icon, String label, String value) {
      final name = Text(label,
          style: TextStyle(fontSize: 13.5, color: c.care.fieldText));
      final shown = Text(value,
          style: TextStyle(
              fontSize: 13.5, fontWeight: FontWeight.w700, color: c.care.navy));
      return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 19, color: c.care.slate),
            const SizedBox(width: 10),
            if (stacked)
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [name, shown]))
            else ...[
              SizedBox(width: 96, child: name),
              Expanded(child: shown),
            ],
          ]));
    }

    final t = kenyaTime(receipt.at);
    return Dialog(
        backgroundColor: c.care.surface,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                      color: c.care.rxGreenSoft, shape: BoxShape.circle),
                  child:
                      SuccessTick(icon: Icons.check, color: c.care.primaryInk)),
              const SizedBox(height: 18),
              Text('Prescription Submitted!',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: c.care.navy)),
              const SizedBox(height: 6),
              Text('Added to ${receipt.patient}’s health record.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: c.care.fieldText)),
              const SizedBox(height: 20),
              Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: c.care.border)),
                  child: Column(children: [
                    row(Icons.person_outline, 'Patient', receipt.patient),
                    Divider(height: 1, color: c.care.border),
                    row(Icons.layers_outlined, 'Pages Sent',
                        '${receipt.pages} page${receipt.pages == 1 ? '' : 's'}'),
                    Divider(height: 1, color: c.care.border),
                    row(Icons.calendar_month_outlined, 'Date & Time',
                        'Today, ${_rxDate(receipt.at)} at ${_rxClock(t)}'),
                  ])),
              const SizedBox(height: 12),
              Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                      color: c.care.rxGreenSoft,
                      borderRadius: BorderRadius.circular(18)),
                  child: Row(children: [
                    Icon(Icons.check_circle,
                        color: c.care.primaryInk, size: 28),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text('Consultation status:',
                              style: TextStyle(
                                  fontSize: 12.5, color: c.care.fieldText)),
                          Text(status,
                              style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                  color: c.care.navy)),
                        ])),
                  ])),
              const SizedBox(height: 12),
              const _RxNote(
                  icon: Icons.lock_outline,
                  tone: _RxNoteTone.neutral,
                  text:
                      'Once a prescription is sent, the decision is final and cannot be changed.'),
              const SizedBox(height: 20),
              SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: FilledButton(
                      onPressed: () => Navigator.pop(c, false),
                      style: FilledButton.styleFrom(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14))),
                      child: const Text('Done',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w800)))),
              if (allowAnother) ...[
                const SizedBox(height: 10),
                SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: OutlinedButton(
                        onPressed: () => Navigator.pop(c, true),
                        style: OutlinedButton.styleFrom(
                            side: BorderSide(color: c.care.primaryInk),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14))),
                        child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('Send Another Prescription',
                                style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                    color: c.care.primaryDark))))),
              ],
            ])));
  }
}

String _relativeAge(String? iso) {
  final t = DateTime.tryParse(iso ?? '');
  if (t == null) return 'Recently';
  final d = DateTime.now().toUtc().difference(t.toUtc());
  if (d.inMinutes < 1) return 'Just now';
  if (d.inHours < 1) return '${d.inMinutes}m ago';
  if (d.inDays < 1) return '${d.inHours}h ago';
  return '${d.inDays}d ago';
}
