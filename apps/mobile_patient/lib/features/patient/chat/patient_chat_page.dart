// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/time/server_clock.dart';
import '../../../core/network/chat_live.dart';
import '../../../core/network/screen_refresh.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'clinical_image_viewer.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../../../core/l10n/patient_display.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/theme/tokens.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/media/camera_return.dart';
import '../../../core/network/api_client.dart';
import '../../../core/notifications/battery_optimization.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../core/widgets/consultation_chat_day.dart';
import '../../../core/widgets/appear.dart';
import '../../../core/widgets/empty_art.dart';
import '../../../core/widgets/person_photo.dart';
import '../../../l10n/app_localizations.dart';
import '../booking/join_eligibility.dart' show formatCountdown;
import '../booking/pre_consult_intake_modal.dart' show deletePickedSourceFile;
import '../modules/afya_module_widgets.dart';
import '../grievance/grievance_modal.dart';
import '../grievance/grievance_repository.dart';
import 'chat_cubit.dart';
import 'chat_models.dart';
import 'chat_repository.dart';
import '../../../core/utils/initials.dart';
import '../../../core/widgets/success_check.dart';
import '../../../core/widgets/photo_review.dart';

/// The chat's own colours (product owner, 2026-12-24: its whites were too
/// faint). White parts are solid with a clear outline; the page behind them
/// still shows the beadwork ring. White text on the patient's own messages
/// reads at 4.5:1 or better.
const _whiteLine = Color(0x73009A73);
const _onMine = Color(0xE6FFFFFF);

/// A chat booked for later: when it unlocks ([opensAt]) and when the
/// consultation starts ([startsAt]).
class ChatLock {
  const ChatLock(
      {required this.opensAt,
      required this.startsAt,
      required this.left,
      required this.onUpload});
  final DateTime opensAt, startsAt;

  /// The time left until [opensAt], by the server's clock.
  final Duration Function() left;

  /// Files for the doctor can be handed in before the chat opens.
  final VoidCallback onUpload;
}

/// `docs/design/prototype/index.html` view-6 — "Consultation Chat & Digital Rx". Scoped
/// to plain-text messaging plus a real "Report Issue" grievance shortcut
/// (M8): the prototype's digital-Rx and patient-history shortcuts in the
/// chat header remain out of scope — those are Doctor-authored actions
/// (`apps/mobile`'s Smart Rx / patient-history screens have no patient-side
/// equivalent contract), so this screen doesn't fabricate buttons for them.
class PatientChatPage extends StatefulWidget {
  const PatientChatPage({
    super.key,
    required this.conversation,
    required this.doctorDisplayName,
    required this.repo,
    this.myUserId,
    this.lock,
    this.onSummary,
  });
  final ChatConversationDto conversation;
  final String doctorDisplayName;
  final ChatRepository repo;
  final String? myUserId;

  /// Set while the chat waits for its booked time: a friendly note stands
  /// where the text box will be.
  final ChatLock? lock;

  /// Opens the summary of a completed consultation.
  final VoidCallback? onSummary;

  @override
  State<PatientChatPage> createState() => _PatientChatPageState();
}

class _PatientChatPageState extends State<PatientChatPage> {
  late final ChatCubit _cubit;
  final _input = TextEditingController();

  /// The send button shows the success check for a moment after a send.
  bool _justSent = false;
  Timer? _sentTimer;
  late final ScreenRefresh _screenRefresh;
  final _acknowledged = <String>{};
  final _displayed = <String>{};
  bool _ackBusy = false;
  DateTime? _refreshFailure;
  StreamSubscription<ChatState>? _stateSubscription;

  /// Rebuilds the moment the chat window closes, so a screen left open turns
  /// read-only and shows "Expired" without being reopened.
  Timer? _expiryTimer;
  late final LiveChatHook _live;

  /// The server's latest word on this chat: when it closes, or that it has.
  late ChatConversationDto _conversation = widget.conversation;

  @override
  void initState() {
    super.initState();
    _input.addListener(() {
      if (mounted) setState(() {});
    });
    _cubit = ChatCubit(widget.repo,
        conversationId: widget.conversation.id,
        myUserId: widget.myUserId,
        appointmentId: widget.conversation.appointmentId,
        onConversation: _heard)
      ..onRefreshOutcome = _refreshObserved
      ..load();
    unawaited(_ack('CHAT_OPENED'));
    unawaited(_ack('CONSULTATION_OPENED'));
    unawaited(_collectPhoto());
    var serverLocked = false;
    _stateSubscription = _cubit.stream.listen((state) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ackRead();
      });
      if (mounted && state.serverLocked != serverLocked) {
        serverLocked = state.serverLocked;
        setState(() {});
      }
    });
    // A live nudge for this conversation fetches it at once.
    _live = LiveChatHook(
        wants: (nudge) => nudge.concerns(widget.conversation.id),
        onNudge: () =>
            unawaited(_screenRefresh.run().catchError((Object _) {})),
        onConnectionChange: () => _screenRefresh.reschedule());
    _screenRefresh = ScreenRefresh(() async {
      await _cubit.poll();
      if (mounted) setState(() {});
    },
        interval: const Duration(seconds: 10),
        // 3 s while the conversation is active, easing to 30 s when quiet;
        // 30 s throughout while live nudges arrive.
        intervalFor: () => _live.pollEvery(_cubit.pollInterval(DateTime.now())),
        hasError: () => _refreshFailure != null,
        networkChanges: widget.repo.connectivity?.changes,
        enabled: () => !_conversation.isExpired && !_cubit.state.serverLocked);
    _planExpiry();
  }

  void _planExpiry() {
    _expiryTimer?.cancel();
    final left = _conversation.timeLeft;
    if (left.isNegative) return;
    _expiryTimer = Timer(left + const Duration(seconds: 1), () {
      if (mounted) setState(() {});
    });
  }

  void _heard(ChatConversationDto conversation) {
    if (!mounted) return;
    setState(() => _conversation = conversation);
    _planExpiry();
  }

  /// The chat opens with the copy kept on the phone; the server's answer
  /// replaces it.
  @override
  void didUpdateWidget(PatientChatPage old) {
    super.didUpdateWidget(old);
    if (identical(old.conversation, widget.conversation)) return;
    _conversation = widget.conversation;
    _planExpiry();
  }

  void _refreshObserved(bool succeeded) {
    if (!succeeded) {
      _refreshFailure ??= DateTime.now().toUtc();
      return;
    }
    final failedAt = _refreshFailure;
    if (failedAt == null) return;
    _refreshFailure = null;
    unawaited(_ackRefreshRecovery(failedAt));
  }

  Future<void> _ackRefreshRecovery(DateTime failedAt) async {
    try {
      await widget.repo.acknowledge(widget.conversation.appointmentId,
          widget.conversation.id, 'CHAT_REFRESH_FAILED',
          clientOccurredAt: failedAt);
      await _ack('CHAT_REFRESH_SUCCEEDED');
    } catch (_) {
      // Retain the client observation until a successful backend acknowledgement.
      _refreshFailure ??= failedAt;
    }
  }

  Future<void> _ack(String event, {List<String> messages = const []}) async {
    try {
      await widget.repo.acknowledge(
          widget.conversation.appointmentId, widget.conversation.id, event,
          messages: messages);
    } catch (_) {
      /* Acknowledgement is retried by the next successful refresh. */
    }
  }

  Future<void> _ackRead() async {
    if (_ackBusy) return;
    final ids = _displayed.difference(_acknowledged).take(50).toList();
    if (ids.isEmpty) return;
    _ackBusy = true;
    try {
      await widget.repo.acknowledge(widget.conversation.appointmentId,
          widget.conversation.id, 'CHAT_READ_ACKNOWLEDGED',
          messages: ids);
      _acknowledged.addAll(ids);
    } catch (_) {/* Retry after the next displayed refresh. */} finally {
      _ackBusy = false;
    }
  }

  @override
  void dispose() {
    _live.dispose();
    _screenRefresh.dispose();
    _expiryTimer?.cancel();
    _sentTimer?.cancel();
    _stateSubscription?.cancel();
    _cubit.close();
    _input.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text;
    // While a message is still sending, a second Send (the keyboard's key)
    // waits; the text stays in the box (bug audit F2: it was cleared unsent).
    if (text.trim().isEmpty ||
        _conversation.isExpired ||
        _cubit.state.sending) {
      return;
    }
    await _cubit.send(text);
    if (mounted && !_cubit.state.notSent) {
      // Only what was sent is cleared; anything typed meanwhile stays.
      if (_input.text == text) _input.clear();
      // The success moment (premium layer A4).
      setState(() => _justSent = true);
      _sentTimer?.cancel();
      _sentTimer = Timer(const Duration(milliseconds: 1100), () {
        if (mounted) setState(() => _justSent = false);
      });
    }
    // Sending makes the chat active: poll fast from now, not after the idle wait.
    _screenRefresh.reschedule();
  }

  /// Paperclip: take a photo or choose one from the gallery, then send it
  /// into the consultation. The picker's own copy is deleted once read.
  Future<void> _attach() async {
    final l10n = AppLocalizations.of(context);
    if (_conversation.isExpired || _cubit.state.uploadingImage) return;
    final source = await showModalBottomSheet<ImageSource>(
        context: context,
        builder: (sheet) => SafeArea(
            child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l10n.chatAttachTitle,
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      Text(l10n.chatAttachSubtitle,
                          style: const TextStyle(
                              fontSize: 13, color: PatientTokens.textSub)),
                      const SizedBox(height: 8),
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.photo_camera_outlined),
                          title: Text(l10n.chatAttachCamera),
                          onTap: () =>
                              Navigator.pop(sheet, ImageSource.camera)),
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.photo_library_outlined),
                          title: Text(l10n.chatAttachGallery),
                          onTap: () =>
                              Navigator.pop(sheet, ImageSource.gallery)),
                    ]))));
    if (source == null || !mounted) return;
    final XFile? file;
    try {
      file = await _camera.pick(_photoPlace, source);
    } catch (_) {
      if (mounted) _attachProblem(l10n.chatAttachInvalid);
      return;
    }
    if (file != null) await _sendPhoto(file);
  }

  CameraReturn get _camera => CameraReturn(widget.repo.api);
  String get _photoPlace => 'chat:${widget.conversation.id}';

  /// Taken for this chat when Android closed the app behind the camera.
  Future<void> _collectPhoto() async {
    final photos = await _camera.collect(_photoPlace);
    if (photos.isNotEmpty) await _sendPhoto(photos.first);
  }

  Future<void> _sendPhoto(XFile file) async {
    if (!mounted) return deletePickedSourceFile(file.path);
    final l10n = AppLocalizations.of(context);
    final name = file.name.toLowerCase();
    final mime = name.endsWith('.png')
        ? 'image/png'
        : name.endsWith('.jpg') || name.endsWith('.jpeg')
            ? 'image/jpeg'
            : null;
    if (mime == null) {
      unawaited(deletePickedSourceFile(file.path));
      _attachProblem(l10n.chatAttachInvalid);
      return;
    }
    if (await file.length() > 10 * 1024 * 1024) {
      unawaited(deletePickedSourceFile(file.path));
      if (mounted) _attachProblem(l10n.chatAttachTooLarge);
      return;
    }
    final bytes = await file.readAsBytes();
    unawaited(deletePickedSourceFile(file.path));
    if (!mounted) return;
    final photo = await reviewPhoto(context, bytes, mime);
    if (photo == null || !mounted) return;
    await _cubit.sendImage(photo.bytes, photo.mimeType);
  }

  Widget _bubble(ChatMessageDto m, ChatState state) {
    final fromMe = widget.myUserId != null && m.senderId == widget.myUserId;
    if (!fromMe) {
      _displayed.add(m.id);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ackRead();
      });
    }
    return _ChatBubble(
        message: m,
        fromMe: fromMe,
        receipt: fromMe ? state.receiptFor(m) : null,
        onViewAttachment: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => ClinicalImageViewer(
                    load: () => widget.repo
                        .clinicalImage(widget.conversation.id, m.id)))));
  }

  void _attachProblem(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screenRefresh.attach(context);
  }

  @override
  Widget build(BuildContext context) {
    final locked = _conversation.isExpired || _cubit.state.serverLocked;
    final l10n = AppLocalizations.of(context);
    final lock = locked ? null : widget.lock;
    return BlocProvider.value(
      value: _cubit,
      child: Scaffold(
        backgroundColor: PatientTokens.bg,
        body: SafeArea(
          child: Column(children: [
            _ChatTopBar(
                name: widget.doctorDisplayName,
                expiresAt: _conversation.expiresAt,
                appointmentId: widget.conversation.appointmentId,
                closed: locked,
                booked: lock != null,
                api: widget.repo.api,
                grievanceRepo: GrievanceRepository(widget.repo.api)),
            if (lock == null)
              _ExpiryBar(
                  expiresAt: _conversation.expiresAt,
                  closed: locked,
                  doctorName: widget.doctorDisplayName),
            if (widget.onSummary != null)
              Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                  child: OutlinedButton.icon(
                      onPressed: widget.onSummary,
                      icon: const Icon(Icons.fact_check_outlined, size: 18),
                      label: Text(l10n.waitingRoomViewSummary))),
            Expanded(
              child: BlocBuilder<ChatCubit, ChatState>(
                builder: (context, state) {
                  if (lock != null) {
                    return ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          for (final m in state.messages) _bubble(m, state),
                          Appear(
                              child: _BookedForLater(
                                  lock: lock,
                                  doctorName: widget.doctorDisplayName)),
                        ]);
                  }
                  if (state.loading && state.messages.isEmpty) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (state.error != null && state.messages.isEmpty) {
                    return ErrorPanel(state.error!, onRetry: _cubit.load);
                  }
                  if (state.messages.isEmpty) {
                    return Center(
                        child: SingleChildScrollView(
                            child: AfyaUnavailableNote(
                                icon: Icons.chat_bubble_outline_rounded,
                                character: AfyaCharacter.doctor,
                                title: l10n.chatNoMessages,
                                body: locked
                                    ? l10n.chatTimeOver
                                    : l10n.chatSayHello(patientDoctorName(
                                        widget.doctorDisplayName)))));
                  }
                  return Appear(
                      child: ListView.builder(
                    reverse: true,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                    padding: const EdgeInsets.all(16),
                    itemCount: state.messages.length +
                        1 +
                        (state.pendingText != null ? 1 : 0),
                    itemBuilder: (_, index) {
                      // A message being sent shows at the bottom (index 0 of
                      // this reversed list) until the server stores it.
                      final pending = state.pendingText;
                      if (pending != null && index == 0) {
                        return _PendingBubble(text: pending);
                      }
                      final i = pending != null ? index - 1 : index;
                      if (i == state.messages.length) {
                        return state.hasOlder
                            ? TextButton(
                                onPressed: state.loadingOlder
                                    ? null
                                    : _cubit.loadOlder,
                                child: Text(state.loadingOlder
                                    ? AppLocalizations.of(context)
                                        .chatLoadingHistory
                                    : AppLocalizations.of(context)
                                        .chatLoadEarlier))
                            : const SizedBox.shrink();
                      }
                      final m = state.messages[state.messages.length - 1 - i];
                      return _bubble(m, state);
                    },
                  ));
                },
              ),
            ),
            if (locked)
              Padding(
                padding: const EdgeInsets.all(14),
                child: Text(l10n.chatWindowClosed,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: PatientTokens.danger, fontSize: 12)),
              )
            else if (lock != null)
              _LockedInput(opensAt: lock.opensAt)
            else
              BlocBuilder<ChatCubit, ChatState>(
                builder: (context, state) => Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  // No fill: the bar sits on the page, so the Kenyan
                  // beadwork ring shows through, as on every other Patient
                  // screen (product owner, 2026-12-23: the chat was white).
                  child: Column(children: [
                    if (state.notSent)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(l10n.chatNotSent,
                              style: const TextStyle(
                                  color: PatientTokens.danger, fontSize: 11)),
                        ),
                      ),
                    if (state.uploadingImage)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(children: [
                          const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 8),
                          Text(l10n.chatAttachSending,
                              style: const TextStyle(fontSize: 12)),
                        ]),
                      )
                    else if (state.imageError != null) ...[
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                            state.imageError!.isEmpty
                                ? l10n.chatAttachFailed
                                : state.imageError!,
                            style: const TextStyle(
                                color: PatientTokens.danger, fontSize: 12)),
                      ),
                      if (state.imagePending)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(
                              onPressed: _cubit.retryImage,
                              child: Text(l10n.chatAttachRetry)),
                        ),
                    ],
                    Row(children: [
                      IconButton(
                          tooltip: l10n.chatAttachTooltip,
                          onPressed: state.uploadingImage ? null : _attach,
                          constraints:
                              const BoxConstraints(minWidth: 48, minHeight: 48),
                          icon: const Icon(Icons.attach_file,
                              color: PatientTokens.primaryDark)),
                      Expanded(
                        child: Container(
                          decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: _whiteLine)),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: TextField(
                            controller: _input,
                            textInputAction: TextInputAction.send,
                            minLines: 1,
                            maxLines: 4,
                            onSubmitted: (_) => _send(),
                            maxLength: 2000,
                            style: const TextStyle(fontSize: 12.5),
                            decoration: InputDecoration(
                                // The pill around the field is the only
                                // border; the theme's outlined states would
                                // draw a second one inside it.
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                disabledBorder: InputBorder.none,
                                errorBorder: InputBorder.none,
                                focusedErrorBorder: InputBorder.none,
                                hintText: l10n.chatInputHint,
                                isDense: true,
                                counterText: '',
                                contentPadding:
                                    const EdgeInsets.symmetric(vertical: 10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                          tooltip: AppLocalizations.of(context).chatSendMessage,
                          onPressed: state.sending || _input.text.trim().isEmpty
                              ? null
                              : _send,
                          style: IconButton.styleFrom(
                              minimumSize: const Size(48, 48),
                              backgroundColor: PatientTokens.primaryDark,
                              foregroundColor: Colors.white,
                              // The spinner and the tick are white.
                              disabledBackgroundColor:
                                  state.sending || _justSent
                                      ? PatientTokens.primaryDark
                                      : PatientTokens.surfaceSubtle),
                          icon: state.sending
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white))
                              : _justSent
                                  ? const SuccessCheck.onGreen(size: 26)
                                  : const Icon(Icons.send, size: 20)),
                    ]),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Matches the Doctor app's chat top bar
/// (apps/mobile/lib/features/doctor/doctor_pages.dart `_ChatTopBar`) exactly
/// — same back-button/avatar sizing, bordered square icon actions and
/// dynamic "active/closed" subtitle — so the consultation chat reads as one
/// consistent design across both apps.
class _ChatTopBar extends StatelessWidget {
  const _ChatTopBar({
    required this.name,
    required this.expiresAt,
    required this.appointmentId,
    required this.closed,
    required this.booked,
    required this.api,
    required this.grievanceRepo,
  });
  final String name;
  final DateTime expiresAt;
  final String appointmentId;
  final bool closed, booked;
  final ApiClient api;
  final GrievanceRepository grievanceRepo;

  @override
  Widget build(BuildContext context) {
    final initials = _initialsOf(name);
    final colors = _avatarColors(appointmentId);
    final l10n = AppLocalizations.of(context);
    // No fill: the header sits on the page, so the beadwork ring shows
    // through (see the input bar).
    return Container(
      padding: const EdgeInsets.fromLTRB(7, 4, 14, 6),
      child: Row(children: [
        Tooltip(
          message: MaterialLocalizations.of(context).backButtonTooltip,
          child: InkWell(
            onTap: () => Navigator.of(context).maybePop(),
            borderRadius: BorderRadius.circular(11),
            // The square is 34; a thumb gets 48.
            child: Container(
              width: 34,
              height: 34,
              margin: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: _whiteLine)),
              alignment: Alignment.center,
              child: const Icon(Icons.arrow_back, size: 18),
            ),
          ),
        ),
        const SizedBox(width: 1),
        PersonPhoto(
          api: api,
          path: appointmentCounterpartPhotoPath(appointmentId),
          size: 36,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: PatientTokens.primary, width: 1.5),
          fallback: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
                color: colors.$1,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: PatientTokens.primary, width: 1.5)),
            alignment: Alignment.center,
            child: Text(initials,
                style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: colors.$2)),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(patientDoctorName(name),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: PatientTokens.text)),
            const SizedBox(height: 3),
            StatusChip(
                closed
                    ? l10n.chatStatusExpired
                    : booked
                        ? l10n.chatStatusBooked
                        : l10n.chatStatusActive,
                key: ValueKey(closed
                    ? 'chat-status-expired'
                    : booked
                        ? 'chat-status-booked'
                        : 'chat-status-active'),
                color: closed
                    ? PatientTokens.surfaceSubtle
                    : PatientTokens.primaryLight,
                textColor:
                    closed ? PatientTokens.textSub : PatientTokens.primaryDark),
          ]),
        ),
        _ChatIconBtn(
          icon: Icons.report_problem_outlined,
          tooltip: l10n.waitingRoomReportIssue,
          onTap: () => showGrievanceModal(
            context,
            appointmentId: appointmentId,
            doctorName: name,
            repo: grievanceRepo,
          ),
        ),
      ]),
    );
  }

  String _initialsOf(String name) => nameInitials(name);
}

const _avatarPalette = <(Color, Color)>[
  (Color(0xFFFEE2E2), Color(0xFFDC2626)),
  (Color(0xFFF3E8FF), Color(0xFF7E22CE)),
  (Color(0xFFFEF3C7), Color(0xFFB45309)),
  (Color(0xFFECFDF5), Color(0xFF047857)),
  (Color(0xFFEFF6FF), Color(0xFF2563EB)),
];
(Color, Color) _avatarColors(String seed) {
  var hash = 0;
  for (final unit in seed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return _avatarPalette[hash % _avatarPalette.length];
}

/// Small square icon-button matching the Doctor app's chat top bar quick
/// actions (`_ChatIconBtn` in doctor_pages.dart).
class _ChatIconBtn extends StatelessWidget {
  const _ChatIconBtn(
      {required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    return Tooltip(
        message: tooltip,
        child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: _whiteLine)),
                alignment: Alignment.center,
                child: Icon(icon,
                    size: 17,
                    color: onTap == null
                        ? PatientTokens.textSub.withValues(alpha: 0.5)
                        : PatientTokens.danger))));
  }
}

/// Matches the Doctor app's chat expiry banner
/// (apps/mobile/lib/features/doctor/doctor_pages.dart `_ChatExpiryBar`)
/// exactly — a single bordered pill with an hourglass/lock icon and inline
/// text, instead of a separate label-plus-chip layout.
class _ExpiryBar extends StatelessWidget {
  const _ExpiryBar(
      {required this.expiresAt,
      required this.closed,
      required this.doctorName});
  final DateTime expiresAt;
  final bool closed;
  final String doctorName;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // A chat consultation closes when its booked time ends; a video
    // consultation keeps a 24-hour follow-up chat (2026-11-20).
    final label = closed
        ? expiresAt.isBefore(ServerClock.now())
            ? l10n.chatClosedAt(consultationChatTime(l10n, expiresAt))
            : l10n.chatTimeOver
        : l10n.chatActiveUntil(patientDoctorName(doctorName),
            consultationChatTime(l10n, expiresAt));
    return Container(
        margin: const EdgeInsets.fromLTRB(14, 8, 14, 0),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
            color: closed ? const Color(0xFFFEF2F2) : const Color(0xFFECFDF5),
            border: Border.all(
                color:
                    closed ? const Color(0xFFFECACA) : const Color(0xFFA7F3D0)),
            borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          Icon(closed ? Icons.lock_outline : Icons.hourglass_bottom,
              size: 14,
              color: closed ? PatientTokens.danger : const Color(0xFF065F46)),
          const SizedBox(width: 6),
          Expanded(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 11,
                      color: closed
                          ? PatientTokens.danger
                          : const Color(0xFF065F46)))),
        ]));
  }
}

/// The note in a chat booked for later: when it unlocks, that a notification
/// will come, and what can be done until then.
class _BookedForLater extends StatefulWidget {
  const _BookedForLater({required this.lock, required this.doctorName});
  final ChatLock lock;
  final String doctorName;
  @override
  State<_BookedForLater> createState() => _BookedForLaterState();
}

class _BookedForLaterState extends State<_BookedForLater> {
  /// False once the phone says it shows no notifications: then none is
  /// promised.
  bool _notifies = true;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    unawaited(BatteryOptimization.status().then((s) {
      if (mounted && s != null) {
        setState(() => _notifies = s.notificationsEnabled);
      }
    }));
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      // On the last day the time left is counted down.
      if (widget.lock.left() < const Duration(days: 1)) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final lock = widget.lock;
    final left = lock.left();
    final early = lock.startsAt.difference(lock.opensAt).inMinutes;
    return Column(children: [
      const EmptyArt(
          character: AfyaCharacter.doctor, icon: Icons.lock_clock_rounded),
      const SizedBox(height: 14),
      Text(l.chatBookedTitle(patientDoctorName(widget.doctorName)),
          textAlign: TextAlign.center,
          style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: PatientTokens.text)),
      const SizedBox(height: 12),
      Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          decoration: BoxDecoration(
              color: PatientTokens.primaryLight,
              borderRadius: BorderRadius.circular(999)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.event_available_rounded,
                size: 18, color: PatientTokens.primaryDark),
            const SizedBox(width: 8),
            Flexible(
                child: Text(consultationChatTime(l, lock.startsAt),
                    style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: PatientTokens.primaryDark))),
          ])),
      const SizedBox(height: 12),
      Text(l.chatBookedBody(early),
          textAlign: TextAlign.center,
          style: const TextStyle(
              fontSize: 13.5, height: 1.5, color: PatientTokens.textSub)),
      if (left < const Duration(days: 1)) ...[
        const SizedBox(height: 8),
        Text(l.chatOpensIn(formatCountdown(left)),
            key: const ValueKey('chat-opens-in'),
            style: const TextStyle(
                fontWeight: FontWeight.w800, color: PatientTokens.primaryDark)),
      ],
      const SizedBox(height: 16),
      AfyaInfoCard(
          icon: _notifies
              ? Icons.notifications_active_rounded
              : Icons.notifications_off_rounded,
          title: _notifies ? l.chatNotifyTitle : l.chatNotifyOffTitle,
          body: _notifies
              ? l.chatNotifyBody
              : l.chatNotifyOffBody(consultationChatTime(l, lock.opensAt))),
      const SizedBox(height: 10),
      AfyaInfoCard(
          icon: Icons.upload_file_rounded,
          title: l.waitingRoomUploadTitle,
          body: l.waitingRoomUploadBody),
      const SizedBox(height: 10),
      OutlinedButton.icon(
          onPressed: lock.onUpload,
          icon: const Icon(Icons.attach_file_rounded),
          label: Text(l.waitingRoomUploadAction)),
    ]);
  }
}

/// Where the text box will be once the chat opens.
class _LockedInput extends StatelessWidget {
  const _LockedInput({required this.opensAt});
  final DateTime opensAt;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Container(
        margin: const EdgeInsets.fromLTRB(14, 8, 14, 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: _whiteLine)),
        child: Row(children: [
          const Icon(Icons.lock_clock_rounded,
              size: 20, color: PatientTokens.primaryDark),
          const SizedBox(width: 10),
          Expanded(
              child: Text(l.chatUnlocksAt(consultationChatTime(l, opensAt)),
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: PatientTokens.textSub))),
        ]));
  }
}

/// Matches the Doctor app's `ClinicalMessageBubble`
/// (apps/mobile/lib/features/doctor/clinical_message_bubble.dart) exactly —
/// same sizing, spacing, attachment row and time styling — so the
/// consultation chat reads as one consistent design across both apps.
class _ChatBubble extends StatelessWidget {
  const _ChatBubble(
      {required this.message,
      required this.fromMe,
      this.receipt,
      this.onViewAttachment});
  final ChatMessageDto message;
  final bool fromMe;

  /// Sent / Read ticks on the patient's own messages (2026-11-17).
  final MessageReceipt? receipt;
  final VoidCallback? onViewAttachment;

  @override
  Widget build(BuildContext context) {
    final text = fromMe ? Colors.white : PatientTokens.text;
    final time = formatTime12h(message.sentAt);
    return Align(
      alignment: fromMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        key: ValueKey('message-${message.id}'),
        constraints:
            BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .82),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: fromMe ? PatientTokens.primaryDark : Colors.white,
          border: fromMe ? null : Border.all(color: _whiteLine),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (message.content.isNotEmpty)
                Text(message.content,
                    style: TextStyle(color: text, height: 1.45)),
              if (message.attachmentId != null) ...[
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.description_outlined, color: text, size: 20),
                  const SizedBox(width: 8),
                  Flexible(
                      child: Text(
                          AppLocalizations.of(context).clinicalImageTitle,
                          style: TextStyle(
                              color: text, fontWeight: FontWeight.w600))),
                ]),
                if (message.attachmentSize != null)
                  Text(
                      '${(message.attachmentSize! / 1024).toStringAsFixed(1)} KiB',
                      style: TextStyle(color: text)),
                TextButton(
                    onPressed: onViewAttachment,
                    style: TextButton.styleFrom(
                        foregroundColor: text, minimumSize: const Size(48, 48)),
                    child:
                        Text(AppLocalizations.of(context).clinicalImageView)),
              ],
              const SizedBox(height: 4),
              Row(mainAxisSize: MainAxisSize.min, children: [
                Text(time,
                    style: TextStyle(
                        fontSize: 11,
                        color: fromMe ? _onMine : PatientTokens.textSub)),
                if (receipt != null) ...[
                  const SizedBox(width: 4),
                  ReceiptTick(receipt: receipt!),
                ],
              ]),
            ]),
      ),
    );
  }
}

/// The delivery tick on the patient's own message: a clock while sending,
/// one tick once stored, two highlighted ticks once the doctor has read it.
class ReceiptTick extends StatelessWidget {
  const ReceiptTick({super.key, required this.receipt});
  final MessageReceipt receipt;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final (icon, color, label) = switch (receipt) {
      MessageReceipt.sending => (
          Icons.schedule_rounded,
          _onMine,
          l10n.chatReceiptSending
        ),
      MessageReceipt.sent => (
          Icons.done_rounded,
          _onMine,
          l10n.chatReceiptSent
        ),
      MessageReceipt.read => (
          Icons.done_all_rounded,
          const Color(0xFFB9F6CA),
          l10n.chatReceiptRead
        ),
    };
    return Semantics(
      label: label,
      child:
          Icon(icon, size: 15, color: color, key: ValueKey('receipt-$receipt')),
    );
  }
}

/// The message being sent, until the server stores it.
class _PendingBubble extends StatelessWidget {
  const _PendingBubble({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerRight,
        child: Container(
          key: const ValueKey('message-pending'),
          constraints:
              BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .82),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: PatientTokens.primaryDark.withValues(alpha: .9),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text,
                    style: const TextStyle(color: Colors.white, height: 1.45)),
                const SizedBox(height: 4),
                const ReceiptTick(receipt: MessageReceipt.sending),
              ]),
        ),
      );
}
