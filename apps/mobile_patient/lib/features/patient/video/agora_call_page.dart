// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'dart:async';

import '../../../core/device/picture_memory.dart';
import '../../../core/network/chat_live.dart';
import '../../../core/notifications/unread_chats.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/video/agora_engine.dart';
import '../../../core/video/call_in_progress.dart';
import '../../../core/video/call_service.dart';
import '../../../core/video/call_controller.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/network/api_client.dart';
import '../booking/booking_models.dart';
import '../booking/booking_repository.dart';
import 'in_call_chat.dart';
import 'mint_failure.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/hold_to_confirm.dart';
import '../../../core/widgets/unread_badge.dart';

/// A call failure in the patient's language, from its stable code (bug audit
/// B6: the English text was shown as-is).
String callFailureText(AppLocalizations t, String? reason,
    {DateTime? opensAt}) {
  switch (reason) {
    case 'NOT_YET_OPEN':
      return opensAt == null
          ? t.callNotYetOpen
          : t.waitingRoomOpensAt(formatEatDateTime(opensAt));
    case 'WINDOW_CLOSED':
      return t.waitingRoomWindowClosed;
    case 'INVALID_STATE':
      return t.callInvalidState;
    case 'NOT_VIDEO':
      return t.callNotVideo;
    case 'NEEDS_REVIEW':
      return t.callNeedsReview;
    case 'ALREADY_LIVE':
      return t.callAlreadyLive;
    case 'UNAUTHENTICATED':
      return t.callSessionExpired;
    case 'FORBIDDEN':
      return t.callForbidden;
    case 'SESSION_RENEWED':
      return t.apiSessionRenewed;
    case 'NETWORK':
      return t.callNetworkUnavailable;
    case 'SERVICE':
      return t.authErrServer;
    case 'VIDEO_SERVICE':
      return t.callVideoServiceFailed;
    case 'DENIED':
      return t.callDenied;
    default:
      return t.callConnectionLost;
  }
}

/// Real Agora RTC consultation call screen. Reuses the existing server
/// contract (`POST /consultations/:id/rtc-token`) exclusively — this screen
/// never mints a token itself and never sees the Agora App Certificate
/// (CLAUDE.md §1.10: Agora RTC SDK only, no custom signaling, certificate
/// stays server-side). Joining, leaving, muting, camera switching and
/// connection-state handling are all delegated to [CallController], which is
/// the directly unit-tested piece (`test/core/video/call_controller_test.dart`);
/// this widget is responsible only for rendering whatever state it reports.
///
/// Supersedes the former `AgoraPlaceholderPage` — same navigation contract
/// (same constructor shape), real media instead of a placeholder.
class AgoraCallPage extends StatefulWidget {
  const AgoraCallPage({
    super.key,
    required this.appointmentId,
    required this.repo,
    this.scheduledStartTime,
    this.loadToken,
    this.loadOpenAt,
    this.loadChat,
    this.peerChatId,
    this.engine,
    this.requestPermissions,
  });
  final String appointmentId;

  /// The chat shown from the in-call chat button (the consultation's own
  /// chat, or the peer session chat); null hides the button.
  final Future<Widget> Function()? loadChat;

  /// A peer call's chat, for the number of unread messages on that button. A
  /// consultation's is found by [appointmentId].
  final String? peerChatId;

  /// Design previews and tests only: a stand-in for the Agora engine and the
  /// camera/microphone permission prompt. Null in the app.
  @visibleForTesting
  final AgoraEngineAdapter? engine;
  @visibleForTesting
  final Future<bool> Function()? requestPermissions;
  final BookingRepository repo;
  final DateTime? scheduledStartTime;

  /// Peer support calls mint from `/peer-requests/:id/rtc-token` instead of
  /// the consultation endpoint and send no consultation telemetry.
  final Future<RtcSessionDto> Function()? loadToken;
  final Future<DateTime?> Function()? loadOpenAt;
  bool get _isPeerCall => loadToken != null;

  @override
  State<AgoraCallPage> createState() => _AgoraCallPageState();
}

class _AgoraCallPageState extends State<AgoraCallPage>
    with WidgetsBindingObserver {
  late final CallController _controller;

  /// Keeps the number on the chat button right while talking: at once when the
  /// live connection is up, every 15 seconds when it is not.
  LiveChatHook? _live;
  Timer? _askUnread;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = CallController(
      engine: widget.engine ?? RealAgoraEngine(),
      mintToken: _mintToken,
      requestPermissions: widget.requestPermissions ?? _requestPermissions,
      telemetrySubmit: widget._isPeerCall
          ? null
          : (events) =>
              widget.repo.submitTelemetryEvents(widget.appointmentId, events),
    )..addListener(_onControllerChanged);
    PictureMemory.startCall();
    _controller.start();
    if (widget.loadChat != null) {
      void ask() => unawaited(UnreadChats.current?.refresh());
      _live = LiveChatHook(wants: (_) => true, onNudge: ask);
      _askUnread = Timer.periodic(const Duration(seconds: 15), (_) {
        if (_live?.live != true) ask();
      });
    }
  }

  int _unread(UnreadChats? unread) =>
      (widget._isPeerCall
          ? unread?.of(widget.peerChatId ?? '')
          : unread?.ofAppointment(widget.appointmentId)) ??
      0;

  /// Mints the RTC token and translates a backend refusal into a typed,
  /// actionable failure using the backend's stable error `code` (not its
  /// text). The Agora engine is never touched on a refusal.
  Future<RtcSessionDto> _mintToken() async {
    Future<RtcSessionDto> mint() =>
        widget.loadToken?.call() ??
        widget.repo.mintRtcToken(widget.appointmentId);
    try {
      try {
        return await mint();
      } on ApiException catch (e) {
        // The server let nobody in yet: asked again, it opens the call.
        if (!e.sessionRenewed) rethrow;
        return await mint();
      }
    } on ApiException catch (e) {
      throw await _authorizationFailure(e);
    }
  }

  Future<CallAuthorizationException> _authorizationFailure(
      ApiException e) async {
    DateTime? opensAt;
    if (e.code == 'NOT_YET_OPEN') {
      // Word it with the real open time when the server will tell us.
      try {
        final peer = widget.loadOpenAt;
        opensAt = peer != null
            ? await peer()
            : (await widget.repo.joinEligibility(widget.appointmentId))
                .joinOpenAt;
      } catch (_) {}
    }
    return mapMintFailure(e, opensAt: opensAt);
  }

  Future<bool> _requestPermissions() async {
    final result = await [Permission.camera, Permission.microphone].request();
    return result.values.every((status) => status.isGranted);
  }

  bool _everConnected = false;

  /// The call is up, also while it reconnects: Android is told, so that it
  /// goes on when the person looks at another app.
  bool _callUp = false;

  Future<void> _announceCall() {
    final t = AppLocalizations.of(context);
    return CallService.start(
        title: t.callRunningTitle, text: t.callRunningBody);
  }

  void _onControllerChanged() {
    final up = _controller.state == CallScreenState.connected ||
        _controller.state == CallScreenState.reconnecting;
    if (up != _callUp) {
      _callUp = up;
      unawaited(up ? _announceCall() : CallService.stop());
    }
    if (_controller.state == CallScreenState.connected && !_everConnected) {
      _everConnected = true;
      if (!widget._isPeerCall) {
        unawaited(CallInProgress.began(widget.appointmentId));
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Not `inactive`: with the notifications pulled down, or the other half
    // of a split screen in use, this page can still be seen.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _controller.handleAppBackgrounded();
    } else if (state == AppLifecycleState.resumed) {
      _controller.handleAppForegrounded();
      if (_callUp) unawaited(_announceCall());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _live?.dispose();
    _askUnread?.cancel();
    _controller.removeListener(_onControllerChanged);
    _controller.leave();
    _controller.dispose();
    PictureMemory.endCall();
    if (_everConnected) unawaited(CallInProgress.ended());
    if (_callUp) unawaited(CallService.stop());
    super.dispose();
  }

  bool _leaving = false;

  Future<void> _leaveAndPop() async {
    // Leaving twice would also close the page underneath.
    if (_leaving) return;
    _leaving = true;
    await _controller.leave();
    if (mounted) Navigator.of(context).pop();
  }

  bool get _inCall =>
      _controller.state == CallScreenState.connected ||
      _controller.state == CallScreenState.reconnecting;

  /// The phone's back button: easy to swipe by accident, so a live call asks
  /// first.
  Future<void> _back() async {
    if (_inCall) {
      final t = AppLocalizations.of(context);
      if (!await confirmByHold(context,
              title: t.callLeaveTitle,
              message: t.callLeaveBody,
              holdLabel: t.callLeaveHold,
              keepLabel: t.callLeaveStay,
              icon: Icons.call_end,
              time: HoldTime.short) ||
          !mounted) {
        return;
      }
    }
    await _leaveAndPop();
  }

  bool get _isRunningLate {
    final scheduled = widget.scheduledStartTime;
    if (scheduled == null) return false;
    return DateTime.now().difference(scheduled) > const Duration(minutes: 5);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final inCall = _inCall;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        await _back();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: patientOverlayStyle(onBlack: inCall),
        child: Scaffold(
          backgroundColor: inCall ? Colors.black : PatientTokens.bg,
          appBar: inCall
              ? null
              : AppBar(
                  backgroundColor: PatientTokens.surface,
                  foregroundColor: PatientTokens.text,
                  title: Text(t.callTitle),
                ),
          body: _buildBody(context, t),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, AppLocalizations t) {
    switch (_controller.state) {
      case CallScreenState.requestingPermissions:
        return _CenteredStatus(
          icon: Icons.mic_none,
          message: t.callRequestingPermissions,
          showSpinner: true,
        );
      case CallScreenState.permissionDenied:
        return _CenteredStatus(
          icon: Icons.videocam_off_outlined,
          message: t.callPermissionDenied,
          actionLabel: t.callOpenSettings,
          onAction: openAppSettings,
        );
      case CallScreenState.authorizing:
        return Column(mainAxisSize: MainAxisSize.min, children: [
          const Spacer(),
          _CenteredStatus(
            icon: Icons.lock_outline,
            message: t.callPreparing,
            showSpinner: true,
          ),
          const Spacer(),
          if (_isRunningLate)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: PatientTokens.warningLight,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(t.callDelayed,
                    style: const TextStyle(
                        fontSize: 11.5, color: PatientTokens.amberText)),
              ),
            ),
        ]);
      case CallScreenState.connecting:
        return _CenteredStatus(
          icon: Icons.sync,
          message: t.callConnecting,
          showSpinner: true,
        );
      case CallScreenState.connected:
      case CallScreenState.reconnecting:
        final chat = widget.loadChat;
        return UnreadChatsBuilder(
            builder: (context, unread) => _InCallView(
                controller: _controller,
                onLeave: _leaveAndPop,
                t: t,
                unread: _unread(unread),
                onChat:
                    chat == null ? null : () => showInCallChat(context, chat)));
      case CallScreenState.failed:
        return _CenteredStatus(
          icon: Icons.cloud_off,
          message:
              '${callFailureText(t, _controller.failureReason, opensAt: _controller.failureOpensAt)}${_controller.diagnostic == null ? '' : '\n\n[${_controller.diagnostic}]'}',
          actionLabel: _controller.retryable ? t.retryButton : null,
          onAction: _controller.retryable ? _controller.retry : null,
        );
      case CallScreenState.left:
        return _CenteredStatus(icon: Icons.call_end, message: t.callEnded);
    }
  }
}

class _InCallView extends StatelessWidget {
  const _InCallView(
      {required this.controller,
      required this.onLeave,
      required this.t,
      this.unread = 0,
      this.onChat});
  final CallController controller;
  final Future<void> Function() onLeave;
  final AppLocalizations t;

  /// Messages waiting in the chat, in red on its button.
  final int unread;

  /// Opens the chat over the call; null hides the button.
  final Future<void> Function()? onChat;

  @override
  Widget build(BuildContext context) {
    final remoteUid = controller.remoteUid;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (remoteUid != null)
          controller.engine.buildRemoteView(
            remoteUid: remoteUid,
            channelId: controller.channelId ?? '',
          )
        else
          Center(
            child: Text(t.callWaitingForOther,
                style: const TextStyle(color: Colors.white70)),
          ),
        // Clear of the phone's own bars, on every side.
        SafeArea(
            child: Stack(children: [
          Positioned(
            right: 16,
            top: 16,
            width: 110,
            height: 150,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: controller.videoEnabled
                  ? controller.engine.buildLocalPreview()
                  : Container(color: PatientTokens.surface),
            ),
          ),
          if (controller.state == CallScreenState.reconnecting)
            Positioned(
              top: 16,
              left: 16,
              right: 146,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(t.callReconnecting,
                    style: const TextStyle(color: Colors.white)),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 24,
            // Five buttons are a little too wide for the narrowest phones.
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _CallControlButton(
                          icon:
                              controller.audioMuted ? Icons.mic_off : Icons.mic,
                          tooltip: controller.audioMuted
                              ? t.callMicOn
                              : t.callMicOff,
                          onTap: controller.toggleMute,
                        ),
                        const SizedBox(width: 16),
                        _CallControlButton(
                          icon: controller.videoEnabled
                              ? Icons.videocam
                              : Icons.videocam_off,
                          tooltip: controller.videoEnabled
                              ? t.callCameraOff
                              : t.callCameraOn,
                          onTap: controller.toggleVideo,
                        ),
                        const SizedBox(width: 16),
                        _CallControlButton(
                          icon: Icons.cameraswitch_outlined,
                          tooltip: t.callCameraSwitch,
                          onTap: controller.switchCamera,
                        ),
                        const SizedBox(width: 16),
                        if (onChat != null) ...[
                          _CallControlButton(
                            key: const ValueKey('call-open-chat'),
                            icon: Icons.chat_bubble_outline_rounded,
                            tooltip: unread > 0
                                ? '${t.callOpenChat}, ${t.unreadMessages(unread)}'
                                : t.callOpenChat,
                            badge: unread,
                            onTap: onChat!,
                          ),
                          const SizedBox(width: 16),
                        ],
                        _LeaveCallButton(
                            label: t.callLeaveHold, onLeave: onLeave),
                      ],
                    ))),
          ),
        ])),
      ],
    );
  }
}

class _CallControlButton extends StatelessWidget {
  const _CallControlButton({
    super.key,
    required this.icon,
    required this.onTap,
    required this.tooltip,
    this.badge = 0,
  });
  final int badge;
  final IconData icon;
  final Future<void> Function() onTap;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Stack(clipBehavior: Clip.none, children: [
            CircleAvatar(
              radius: 26,
              backgroundColor: Colors.white24,
              child: Icon(icon, color: Colors.white),
            ),
            Positioned(right: -3, top: -3, child: UnreadBadge(badge)),
          ]),
        ));
  }
}

/// Leaves the call when held, in one gesture: quick enough to get out of a
/// call in a hurry, safe from a stray thumb. A short tap says what to do.
class _LeaveCallButton extends StatelessWidget {
  const _LeaveCallButton({required this.label, required this.onLeave});
  final String label;
  final Future<void> Function() onLeave;

  @override
  Widget build(BuildContext context) => HoldArea(
      key: const ValueKey('call-leave'),
      time: HoldTime.short,
      label: label,
      onHeld: onLeave,
      builder: (context, fill, letGoEarly) =>
          Stack(clipBehavior: Clip.none, children: [
            const CircleAvatar(
                radius: 26,
                backgroundColor: Colors.red,
                child: Icon(Icons.call_end, color: Colors.white)),
            if (fill > 0)
              Positioned(
                  left: -6,
                  top: -6,
                  right: -6,
                  bottom: -6,
                  child: CircularProgressIndicator(
                      value: fill, strokeWidth: 4, color: Colors.white)),
            if (letGoEarly)
              Positioned(
                  right: 0,
                  bottom: 66,
                  child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 9),
                      decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(12)),
                      child: Text(label,
                          softWrap: false,
                          style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: Colors.white)))),
          ]));
}

class _CenteredStatus extends StatelessWidget {
  const _CenteredStatus({
    required this.icon,
    required this.message,
    this.showSpinner = false,
    this.actionLabel,
    this.onAction,
  });
  final IconData icon;
  final String message;
  final bool showSpinner;
  final String? actionLabel;
  final Future<void> Function()? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (showSpinner)
            const CircularProgressIndicator()
          else
            Icon(icon, size: 52, color: PatientTokens.textSub),
          const SizedBox(height: 16),
          Text(message, textAlign: TextAlign.center),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 16),
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ]),
      ),
    );
  }
}
