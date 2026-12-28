// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/device/picture_memory.dart';
import '../../core/widgets/hold_to_confirm.dart';
import '../../core/theme/care_colors.dart';
import '../../core/theme/care_theme.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/network/api_client.dart';
import '../../core/network/chat_live.dart';
import '../../core/notifications/unread_chats.dart';
import '../../core/video/agora_engine.dart';
import '../../core/video/call_in_progress.dart';
import '../../core/video/call_service.dart';
import '../../core/video/call_controller.dart';
import '../../core/video/join_eligibility.dart';
import '../../core/video/mint_failure.dart';
import '../../core/widgets/unread_badge.dart';
import 'call_close_out_page.dart';
import 'call_files.dart';
import 'doctor_cubit.dart';
import 'doctor_pages.dart' show ChatThreadPage;
import 'doctor_repository.dart';
import 'in_call_chat.dart';

/// Real Agora RTC consultation call screen. Reuses the existing server
/// contract (`POST /consultations/:id/rtc-token`) exclusively — this screen
/// never mints a token itself and never sees the Agora App Certificate
/// (CLAUDE.md Â§1.10: Agora RTC SDK only, no custom signaling, certificate
/// stays server-side). Joining, leaving, muting, camera switching and
/// connection-state handling are all delegated to [CallController], which is
/// the directly unit-tested piece (`test/core/video/call_controller_test.dart`);
/// this widget is responsible only for rendering whatever state it reports.
class AgoraPage extends StatefulWidget {
  const AgoraPage(
      {super.key,
      required this.appointmentId,
      this.closeOutOnExit = false,
      this.loadJoin,
      this.loadToken,
      this.loadChat,
      this.peerChatId,
      this.engine,
      this.requestPermissions});
  final String appointmentId;

  /// The chat shown from the in-call chat button. Peer support calls pass
  /// their session chat; doctor consultations default to the appointment's
  /// own conversation (video consultations have one too).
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

  /// Peer Navigator support calls pass their own join and token endpoints
  /// (`/peer-requests/:id/call` and `/rtc-token`); the timing rules are the
  /// same as a doctor consultation. Null for doctor consultations.
  final Future<JoinEligibility?> Function()? loadJoin;
  final Future<Map<String, dynamic>> Function()? loadToken;
  bool get isPeerCall => loadToken != null;

  /// Opened from the post-call close-out ("Rejoin call"): any exit returns
  /// there, even if this attempt never connects.
  final bool closeOutOnExit;
  @override
  State<AgoraPage> createState() => _AgoraPageState();
}

class _AgoraPageState extends State<AgoraPage> with WidgetsBindingObserver {
  late final CallController _controller;

  /// Server-derived join eligibility. The call is only STARTED (permissions,
  /// token request, Agora engine) once the server says the window is open; until
  /// then this screen shows when the room opens, with a countdown. The token
  /// mint remains the authoritative check at the real join boundary.
  JoinEligibility? _join;
  Timer? _ticker;
  bool _started = false;
  bool _checking = true;

  /// The call reached "connected" at least once: ending it requires the
  /// close-out (product-owner rule, 2026-11-13).
  bool _everConnected = false;

  /// What waits behind the chat button: unread messages and, for a doctor, the
  /// patient's files. Null until the call starts.
  CallFiles? _files;
  LiveChatHook? _live;
  Timer? _askNews;
  Timer? _stillHere;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Taken now: "the doctor left" is also reported while this page closes.
    final reports = widget.isPeerCall ? null : _repo;
    _controller = CallController(
      engine: widget.engine ?? RealAgoraEngine(),
      mintToken: _mintToken,
      requestPermissions: widget.requestPermissions ?? _requestPermissions,
      telemetrySubmit: (events) async =>
          reports?.telemetry(widget.appointmentId, events),
    )..addListener(_onControllerChanged);
    unawaited(_bootstrap());
  }

  DoctorRepository get _repo => context.read<DoctorCubit>().repo;

  Future<JoinEligibility?> _loadJoin() async => widget.loadJoin != null
      ? await widget.loadJoin!()
      : await _repo.joinEligibility(widget.appointmentId);

  Future<void> _bootstrap() async {
    JoinEligibility? join;
    try {
      join = await _loadJoin();
    } catch (_) {
      // Eligibility unknown (offline / older backend): do not invent a lock;
      // the token request below is still authoritative and its refusal is
      // mapped to an actionable message.
    }
    if (!mounted) return;
    setState(() {
      _join = join;
      _checking = false;
    });
    if (joinIsOpen(join)) {
      _startCall();
      return;
    }
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted || _started) return;
      final current = _join;
      if (current != null && current.isOpen()) {
        // Local clock says open: revalidate with the server before starting.
        _ticker?.cancel();
        JoinEligibility? fresh;
        try {
          fresh = await _loadJoin();
        } catch (_) {}
        if (!mounted) return;
        if (joinIsOpen(fresh)) {
          _startCall();
        } else {
          setState(() => _join = fresh);
          _ticker = Timer.periodic(const Duration(seconds: 5), (_) async {
            try {
              final again = await _loadJoin();
              if (!mounted || _started) return;
              if (again != null && again.isOpen()) {
                _ticker?.cancel();
                _startCall();
              } else {
                setState(() => _join = again);
              }
            } catch (_) {}
          });
        }
      } else {
        setState(() {});
      }
    });
  }

  void _startCall() {
    if (_started || !mounted) return;
    _ticker?.cancel();
    setState(() => _started = true);
    PictureMemory.startCall();
    _controller.start();
    _watchNews();
    if (widget.isPeerCall) return;
    final repo = _repo;
    _stillHere = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_controller.state == CallScreenState.connected) {
        unawaited(repo.stillInCall(widget.appointmentId));
      }
    });
  }

  /// Messages come at once over the live connection; files, and messages when
  /// that connection is down, are asked for every 15 seconds.
  void _watchNews() {
    if (_chatLoader == null) return;
    void messages() => unawaited(UnreadChats.current?.refresh());
    _live = LiveChatHook(wants: (_) => true, onNudge: messages);
    if (!widget.isPeerCall) {
      final repo = _repo;
      _files = CallFiles(
          () => repo.callFiles(widget.appointmentId), repo.seenCallFiles);
      unawaited(_files!.refresh());
    }
    _askNews = Timer.periodic(const Duration(seconds: 15), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
        return;
      }
      _askForNews();
    });
  }

  void _askForNews() {
    if (_live?.live != true) unawaited(UnreadChats.current?.refresh());
    unawaited(_files?.refresh());
  }

  /// The red number on the chat button.
  int _news(UnreadChats? unread) =>
      (_files?.unseen ?? 0) +
      ((widget.isPeerCall
              ? unread?.of(widget.peerChatId ?? '')
              : unread?.ofAppointment(widget.appointmentId)) ??
          0);

  /// Mints the RTC token and translates a backend refusal into a typed,
  /// actionable failure using the backend's stable error `code` (not its text).
  Future<RtcTokenData> _mintToken() async {
    try {
      final data = widget.loadToken != null
          ? await widget.loadToken!()
          : await _repo.rtcToken(widget.appointmentId);
      return RtcTokenData.fromJson(Map<String, dynamic>.from(data));
    } on ApiException catch (e) {
      DateTime? opensAt;
      if (e.code == 'NOT_YET_OPEN') {
        try {
          opensAt = (await _loadJoin())?.joinOpenAt;
        } catch (_) {}
      }
      throw mapMintFailure(e, opensAt: opensAt);
    }
  }

  Future<bool> _requestPermissions() async {
    final result = await [Permission.camera, Permission.microphone].request();
    return result.values.every((status) => status.isGranted);
  }

  /// Null when this call has no chat to show.
  Future<Widget> Function()? get _chatLoader {
    if (widget.loadChat != null) return widget.loadChat;
    if (widget.isPeerCall) return null;
    return () async {
      final chat = await _repo.conversationForAppointment(
          CallCloseOutPage.resolve(context, widget.appointmentId));
      return ChatThreadPage(chat: chat, inCall: true, files: _files);
    };
  }

  /// The call is up, also while it reconnects: Android is told, so that it
  /// goes on when the person looks at another app.
  bool _callUp = false;

  Future<void> _announceCall() {
    return CallService.start(
        title: 'Call in progress', text: 'Tap to return to your call');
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
      if (!widget.isPeerCall) {
        unawaited(CallInProgress.began(widget.appointmentId));
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_started) return;
    // Not `inactive`: with the notifications pulled down, or the other half
    // of a split screen in use, this page can still be seen.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _controller.handleAppBackgrounded();
    } else if (state == AppLifecycleState.resumed) {
      _controller.handleAppForegrounded();
      if (_callUp) unawaited(_announceCall());
      if (_askNews != null) _askForNews();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _askNews?.cancel();
    _stillHere?.cancel();
    _live?.dispose();
    _files?.dispose();
    _controller.removeListener(_onControllerChanged);
    if (_started) _controller.leave();
    _controller.dispose();
    if (_started) PictureMemory.endCall();
    if (_everConnected) unawaited(CallInProgress.ended());
    if (_callUp) unawaited(CallService.stop());
    super.dispose();
  }

  bool _asking = false;

  /// A live call never ends by a slip (product owner, 2026-12-24): it asks,
  /// then wants the button held. A call that is not up is simply left.
  Future<void> _askToLeave() async {
    if (_controller.state != CallScreenState.connected &&
        _controller.state != CallScreenState.reconnecting) {
      return _leaveAndPop();
    }
    if (_asking) return;
    _asking = true;
    final leave = await confirmByHold(context,
        title: 'End this call?',
        message: widget.isPeerCall
            ? 'The call ends for you. You can call again from the chat while the session is open.'
            : 'The call ends for you. Next, you send the prescription or record that none is needed.',
        holdLabel: 'Hold to end call',
        icon: Icons.call_end,
        cancelLabel: 'Keep talking',
        danger: true);
    _asking = false;
    if (leave && mounted) await _leaveAndPop();
  }

  Future<void> _leaveAndPop() async {
    // The Doctor ending a consultation call tells the server first, so the
    // empty room is a normal end rather than an interrupted call that needs
    // review (product owner decision 2026-12-23). Best effort and short:
    // leaving never waits long on it, and the server accepts it after the
    // leave too.
    var told = !_started;
    if (_started && !widget.isPeerCall) {
      try {
        await _repo
            .endCall(widget.appointmentId)
            .timeout(const Duration(seconds: 3));
        told = true;
      } catch (_) {
        // Already reported by the repository; the call still ends, and the
        // close-out keeps telling the server.
      }
    }
    if (_started) await _controller.leave();
    if (!mounted) return;
    if (!widget.isPeerCall && (_everConnected || widget.closeOutOnExit)) {
      Navigator.of(context).pushReplacement(MaterialPageRoute(
          builder: (_) => CallCloseOutPage(
              callEndTold: told,
              appointment:
                  CallCloseOutPage.resolve(context, widget.appointmentId))));
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        await _askToLeave();
      },
      // The clock and battery stay readable on the black page.
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: careOverlayStyle(Brightness.dark),
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: _controller.state == CallScreenState.connected ||
                  _controller.state == CallScreenState.reconnecting
              ? null
              : AppBar(
                  // White on the call's black page, in every theme.
                  backgroundColor: Colors.black,
                  foregroundColor: Colors.white,
                  titleTextStyle: Theme.of(context)
                      .appBarTheme
                      .titleTextStyle
                      ?.copyWith(color: Colors.white),
                  title: const Text('Consultation call')),
          body: _buildBody(context),
        ),
      ),
    );
  }

  Widget _preJoinBody() {
    final join = _join;
    if (_checking) {
      return const _CenteredStatus(
        icon: Icons.lock_clock,
        message: 'Checking the consultation room…',
        showSpinner: true,
      );
    }
    if (join == null) {
      return const _CenteredStatus(
          icon: Icons.lock_clock,
          message: 'Preparing your call…',
          showSpinner: true);
    }
    final gate = join.gate();
    final String message;
    if (gate == JoinGateState.locked) {
      message =
          '${joinDenialText('NOT_YET_OPEN', opensAt: join.joinOpenAt)}\n\nOpens in ${formatCountdown(join.untilOpen())}';
    } else if (gate == JoinGateState.closed) {
      message = joinDenialText('WINDOW_CLOSED');
    } else {
      message = joinDenialText(join.reason);
    }
    return _CenteredStatus(
      icon: Icons.lock_clock,
      message: message,
      actionLabel: gate == JoinGateState.locked ? null : 'Back',
      onAction: gate == JoinGateState.locked ? null : _leaveAndPop,
    );
  }

  Widget _buildBody(BuildContext context) {
    if (!_started) return _preJoinBody();
    switch (_controller.state) {
      case CallScreenState.requestingPermissions:
        return const _CenteredStatus(
          icon: Icons.mic_none,
          message: 'Requesting camera and microphone access…',
          showSpinner: true,
        );
      case CallScreenState.permissionDenied:
        return const _CenteredStatus(
          icon: Icons.videocam_off_outlined,
          message:
              'Camera and microphone access is required to join this call.',
          actionLabel: 'Open Settings',
          onAction: openAppSettings,
        );
      case CallScreenState.authorizing:
        return const _CenteredStatus(
          icon: Icons.lock_outline,
          message: 'Preparing your call…',
          showSpinner: true,
        );
      case CallScreenState.connecting:
        return const _CenteredStatus(
          icon: Icons.sync,
          message: 'Connecting…',
          showSpinner: true,
        );
      case CallScreenState.connected:
      case CallScreenState.reconnecting:
        final chat = _chatLoader;
        final files = _files;
        return UnreadChatsBuilder(
            builder: (context, unread) => ListenableBuilder(
                listenable: files ?? const AlwaysStoppedAnimation(0),
                builder: (context, _) => _InCallView(
                    controller: _controller,
                    onLeave: _askToLeave,
                    news: _news(unread),
                    onChat: chat == null
                        ? null
                        : () => showInCallChat(context, chat))));
      case CallScreenState.failed:
        return _CenteredStatus(
          icon: Icons.cloud_off,
          message:
              '${_controller.errorMessage ?? 'The consultation call could not be connected.'}${_controller.diagnostic == null ? '' : '\n\n[${_controller.diagnostic}]'}',
          actionLabel: _controller.retryable ? 'Retry' : null,
          onAction: _controller.retryable ? _controller.retry : null,
        );
      case CallScreenState.left:
        return const _CenteredStatus(
          icon: Icons.call_end,
          message: 'Call ended.',
        );
    }
  }
}

class _InCallView extends StatelessWidget {
  const _InCallView(
      {required this.controller,
      required this.onLeave,
      this.news = 0,
      this.onChat});
  final CallController controller;
  final Future<void> Function() onLeave;

  /// Unread messages and unseen files, in red on the chat button.
  final int news;

  /// Opens the consultation chat over the call; null hides the button.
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
          const Center(
            child: Text('Waiting for the other participant to join…',
                style: TextStyle(color: Colors.white70)),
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
                  : Container(color: context.care.surfaceSubtle),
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
                child: const Text('Reconnecting…',
                    style: TextStyle(color: Colors.white)),
              ),
            ),
          // Title from panel 6. The elapsed timer, notes and checklist on the
          // board are not built: the first needs a start time the call layer
          // does not expose, the rest have no backend. In-call chat is the
          // chat button below.
          const Positioned(
            left: 16,
            top: 16,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.all(Radius.circular(10)),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Text('Video Consultation',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w800)),
              ),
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
                          onTap: controller.toggleMute,
                        ),
                        const SizedBox(width: 16),
                        _CallControlButton(
                          icon: controller.videoEnabled
                              ? Icons.videocam
                              : Icons.videocam_off,
                          onTap: controller.toggleVideo,
                        ),
                        const SizedBox(width: 16),
                        _CallControlButton(
                          icon: Icons.cameraswitch_outlined,
                          onTap: controller.switchCamera,
                        ),
                        const SizedBox(width: 16),
                        if (onChat != null) ...[
                          _CallControlButton(
                            key: const ValueKey('call-open-chat'),
                            icon: Icons.chat_bubble_outline_rounded,
                            tooltip: news > 0 ? 'Chat, $news new' : 'Chat',
                            badge: news,
                            onTap: onChat!,
                          ),
                          const SizedBox(width: 16),
                        ],
                        _CallControlButton(
                          icon: Icons.call_end,
                          tooltip: 'End call',
                          background: Colors.red,
                          onTap: onLeave,
                        ),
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
    this.background,
    this.tooltip,
    this.badge = 0,
  });
  final int badge;
  final IconData icon;
  final Future<void> Function() onTap;
  final Color? background;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final button = InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Stack(clipBehavior: Clip.none, children: [
        CircleAvatar(
          radius: 26,
          backgroundColor: background ?? Colors.white24,
          child: Icon(icon, color: Colors.white),
        ),
        Positioned(right: -3, top: -3, child: UnreadBadge(badge)),
      ]),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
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
            Icon(icon, size: 52, color: Colors.white70),
          const SizedBox(height: 16),
          Text(message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white)),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 16),
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ]),
      ),
    );
  }
}
