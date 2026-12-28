// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../features/patient/booking/booking_models.dart';
import '../network/client_error_reporter.dart';
import 'agora_engine.dart';

/// What the call screen is currently showing — every state the user's own
/// requirements named (loading, connecting, connected, reconnecting, failed)
/// plus the two that genuinely precede them for a real SDK session
/// (permission request, and its denial).
enum CallScreenState {
  requestingPermissions,
  permissionDenied,
  authorizing,
  connecting,
  connected,
  reconnecting,
  failed,
  left,
}

/// Drives one consultation call end-to-end: permission request → token mint
/// → engine join → connected/reconnecting/failed, plus the in-call controls
/// (mute, camera toggle/switch, leave) and token renewal. Deliberately knows
/// nothing about Agora types directly (only [AgoraEngineAdapter]'s own
/// vocabulary) and nothing about HTTP (only the injected [mintToken]
/// callback) — both are real implementations in production and fakes in
/// `call_controller_test.dart`, which is what makes this state machine
/// directly unit-testable without a platform channel or a network call.
///
/// This controller never marks anything "attended" or "completed" and never
/// submits any clinical/financial side effect — leaving a call is just
/// leaving a call. Consultation completion remains an entirely separate,
/// Doctor-initiated action elsewhere in the system.
class CallController extends ChangeNotifier {
  CallController({
    required this.engine,
    required this.mintToken,
    required this.requestPermissions,
    this.telemetrySubmit,
    this.telemetryPerspective = 'PATIENT',
  });

  final AgoraEngineAdapter engine;
  final Future<RtcSessionDto> Function() mintToken;

  /// Returns true only if BOTH camera and microphone are granted. Injected
  /// so tests can simulate grant/deny without touching the OS permission
  /// dialog.
  final Future<bool> Function() requestPermissions;
  final Future<void> Function(List<Map<String, dynamic>> events)?
      telemetrySubmit;
  final String telemetryPerspective;

  CallScreenState state = CallScreenState.requestingPermissions;
  RtcSessionDto? _session;
  String? get channelId => _session?.channelName;
  int? remoteUid;
  bool audioMuted = false;
  bool videoEnabled = true;
  String? errorMessage;

  /// Stable code for the failure, so the screen can word it in the patient's
  /// language (bug audit B6: [errorMessage] is English): a backend code such
  /// as `NOT_YET_OPEN`, or `NETWORK`, `VIDEO_SERVICE`, `CONNECTION_LOST`.
  String? failureReason;
  DateTime? failureOpensAt;

  /// Sanitized stage/reason line (never tokens or clinical data) for support.
  String? diagnostic;

  /// False when the failure is a deterministic server denial (room not open,
  /// window closed, invalid state, needs review): retrying cannot help.
  bool retryable = true;
  bool _disposed = false;
  bool _wasVideoEnabledBeforeBackground = true;
  Timer? _tokenRenewalGuard;
  Timer? _telemetryFlushTimer;
  final List<Map<String, dynamic>> _telemetryQueue = <Map<String, dynamic>>[];
  bool _joinedAtLeastOnce = false;

  /// True only after the engine's own connection-state callback has reported
  /// `connected` at least once. Deliberately distinct from
  /// [_joinedAtLeastOnce]: the Agora SDK's documented event order for every
  /// successful join is `onConnectionStateChanged(connecting)` ->
  /// `onJoinChannelSuccess` -> `onConnectionStateChanged(connected)` — that
  /// last, SDK-driven `connected` event for the *original* join would
  /// otherwise be indistinguishable from a genuine reconnect if gated on
  /// [_joinedAtLeastOnce] alone (which [_onJoinSuccess] already set to true
  /// one callback earlier), misreporting every ordinary, never-interrupted
  /// call as a reconnect in clinical telemetry.
  bool _hasReachedConnectedBefore = false;

  void _queueTelemetry(String suffix) {
    if (telemetrySubmit == null || _disposed) return;
    if (_telemetryQueue.length >= 20) _telemetryQueue.removeAt(0);
    _telemetryQueue.add({
      'event_type': '${telemetryPerspective}_$suffix',
      'occurred_at': DateTime.now().toUtc().toIso8601String(),
    });
    _telemetryFlushTimer ??= Timer(const Duration(seconds: 1), _flushTelemetry);
  }

  void _flushTelemetry() {
    _telemetryFlushTimer = null;
    if (_telemetryQueue.isEmpty || telemetrySubmit == null || _disposed) return;
    final events = List<Map<String, dynamic>>.from(_telemetryQueue);
    _telemetryQueue.clear();
    unawaited(telemetrySubmit!(events));
  }

  Future<void> start() async {
    _setState(CallScreenState.requestingPermissions);
    final granted = await requestPermissions();
    if (_disposed) return;
    if (!granted) {
      _setState(CallScreenState.permissionDenied);
      return;
    }
    await _authorizeAndJoin();
  }

  Future<void> _authorizeAndJoin() async {
    _setState(CallScreenState.authorizing);
    diagnostic = null;
    retryable = true;
    var stage = 'token';
    try {
      // Server authorization FIRST. When the room is not open (or the
      // appointment/session is not joinable) the backend refuses here with a
      // stable code and the Agora engine is never initialised.
      final session = await mintToken();
      if (_disposed) return;
      _session = session;
      stage = 'engine_init';
      await engine.initialize(session.appId);
      if (_disposed) return;
      engine.setEventHandlers(
        onJoinSuccess: _onJoinSuccess,
        onRemoteUserJoined: _onRemoteUserJoined,
        onRemoteUserLeft: _onRemoteUserLeft,
        onConnectionStateChanged: _onConnectionStateChanged,
        onTokenWillExpire: _onTokenWillExpire,
        onError: _onEngineError,
      );
      await engine.enableVideoAndStartPreview();
      if (_disposed) return;
      await _keepSwitchedOff();
      if (_disposed) return;
      _setState(CallScreenState.connecting);
      stage = 'join';
      await engine.joinChannel(
        token: session.token,
        channelId: session.channelName,
        uid: session.uid,
      );
    } catch (error) {
      if (_disposed) return;
      if (error is CallAuthorizationException) {
        // A backend decision (too early / expired / invalid state / needs
        // review / offline / service) with wording already derived from its
        // stable code — never reported as an Agora or generic failure.
        errorMessage = error.userMessage;
        failureReason = error.reason;
        failureOpensAt = error.opensAt;
        retryable = error.retryable;
        diagnostic = 'stage=token reason=${error.reason}';
      } else if (stage == 'token') {
        errorMessage =
            'Network unavailable. Check your connection and try again.';
        failureReason = 'NETWORK';
        diagnostic = 'stage=token type=${clientErrorKind(error)}';
      } else {
        // An actual video-service (Agora) failure after authorization.
        // Sanitized by construction: stage and exception type only.
        errorMessage =
            'The video service could not be started or reached. Please try again.';
        failureReason = 'VIDEO_SERVICE';
        diagnostic = 'stage=$stage type=${clientErrorKind(error)}';
      }
      _setState(CallScreenState.failed);
    }
  }

  void _onJoinSuccess() {
    if (_disposed) return;
    _joinedAtLeastOnce = true;
    _queueTelemetry('JOINED');
    _setState(CallScreenState.connected);
    unawaited(_keepSwitchedOff().catchError((_) {}));
  }

  void _onRemoteUserJoined(int uid) {
    if (_disposed) return;
    remoteUid = uid;
    notifyListeners();
  }

  void _onRemoteUserLeft(int uid) {
    if (_disposed) return;
    if (remoteUid == uid) {
      remoteUid = null;
      notifyListeners();
    }
  }

  void _onConnectionStateChanged(CallConnectionState connectionState) {
    if (_disposed) return;
    switch (connectionState) {
      case CallConnectionState.connecting:
        if (state != CallScreenState.connected) {
          _setState(CallScreenState.connecting);
        }
        break;
      case CallConnectionState.connected:
        if (_hasReachedConnectedBefore) _queueTelemetry('RECONNECTED');
        _hasReachedConnectedBefore = true;
        _setState(CallScreenState.connected);
        break;
      case CallConnectionState.reconnecting:
        if (_joinedAtLeastOnce) _queueTelemetry('RECONNECTING');
        _setState(CallScreenState.reconnecting);
        break;
      case CallConnectionState.failed:
        if (_joinedAtLeastOnce) _queueTelemetry('DISCONNECTED');
        errorMessage =
            'The connection was lost and could not be recovered. Please try again.';
        failureReason = 'CONNECTION_LOST';
        _setState(CallScreenState.failed);
        break;
      case CallConnectionState.left:
        if (_joinedAtLeastOnce) _queueTelemetry('DISCONNECTED');
        if (state != CallScreenState.failed) {
          _setState(CallScreenState.left);
        }
        break;
    }
  }

  void _onTokenWillExpire() {
    // Fire-and-forget by design: a renewal failure must not interrupt an
    // otherwise-healthy call. If it genuinely fails, the token then expires
    // for real and the SDK's own connection-state callback (above) reports
    // the resulting disconnect/failure honestly — never papered over.
    _tokenRenewalGuard?.cancel();
    _tokenRenewalGuard = Timer(Duration.zero, () async {
      try {
        final fresh = await mintToken();
        if (_disposed) return;
        _session = fresh;
        await engine.renewToken(fresh.token);
      } catch (_) {
        // Swallowed — see comment above.
      }
    });
  }

  void _onEngineError(String reason) {
    if (_disposed) return;
    if (state == CallScreenState.connected ||
        state == CallScreenState.reconnecting) {
      // The call itself is still up, for example when another app took the
      // camera. If it ends, the connection state says so.
      diagnostic = 'stage=in_call type=engine_error';
      return;
    }
    errorMessage = reason;
    failureReason = 'VIDEO_SERVICE';
    _setState(CallScreenState.failed);
  }

  Future<void> retry() async {
    errorMessage = null;
    failureReason = null;
    failureOpensAt = null;
    remoteUid = null;
    await engine.release();
    await start();
  }

  Future<void> toggleMute() async {
    audioMuted = !audioMuted;
    notifyListeners();
    await engine.muteLocalAudio(audioMuted);
  }

  Future<void> toggleVideo() async {
    videoEnabled = !videoEnabled;
    notifyListeners();
    await engine.muteLocalVideo(!videoEnabled);
  }

  Future<void> switchCamera() => engine.switchCamera();

  bool _left = false;

  /// Idempotent: a widget's `dispose()` calling this again after its own
  /// explicit "leave and pop" action already called it (`Navigator.pop`
  /// synchronously triggers `State.dispose()`, which has no way to know the
  /// leave already happened) must never queue a second `DISCONNECTED`
  /// telemetry event or re-release an already-released engine for the same
  /// call.
  Future<void> leave() async {
    if (_left) return;
    _left = true;
    _tokenRenewalGuard?.cancel();
    await engine.release();
    if (_joinedAtLeastOnce) {
      _queueTelemetry('DISCONNECTED');
      _flushTelemetry();
    }
    if (_disposed) return;
    _setState(CallScreenState.left);
  }

  bool _away = false;

  /// The person went to another app: the camera rests (privacy, battery, and
  /// that app may need it) without leaving the channel. The voice goes on for
  /// as long as Android allows it.
  Future<void> handleAppBackgrounded() async {
    _away = true;
    if (state != CallScreenState.connected &&
        state != CallScreenState.reconnecting) {
      return;
    }
    _wasVideoEnabledBeforeBackground = videoEnabled;
    if (videoEnabled) {
      await engine.muteLocalVideo(true);
    }
  }

  /// Back in the app: the call goes on as it was left. A connection that was
  /// lost meanwhile is made again, and so is a call that waited for a
  /// permission the person has just given in Settings.
  Future<void> handleAppForegrounded() async {
    final wasAway = _away;
    _away = false;
    if (wasAway && state == CallScreenState.permissionDenied) return start();
    if (wasAway &&
        state == CallScreenState.failed &&
        _joinedAtLeastOnce &&
        retryable) {
      return retry();
    }
    if (state != CallScreenState.connected &&
        state != CallScreenState.reconnecting) {
      return;
    }
    if (_wasVideoEnabledBeforeBackground && videoEnabled) {
      await engine.muteLocalVideo(false);
    }
  }

  /// A new engine starts with both on: what was switched off stays off, or a
  /// rejoined call would say "muted" while the other side can hear. So does
  /// the camera when the call connects while the person is in another app.
  Future<void> _keepSwitchedOff() async {
    if (audioMuted) await engine.muteLocalAudio(true);
    if (_away) _wasVideoEnabledBeforeBackground = videoEnabled;
    if (!videoEnabled || _away) await engine.muteLocalVideo(true);
  }

  void _setState(CallScreenState next) {
    state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _tokenRenewalGuard?.cancel();
    _telemetryFlushTimer?.cancel();
    _flushTelemetry();
    super.dispose();
  }
}

/// Thrown by an injected `mintToken` when the backend refuses to issue a token.
/// Keeps [CallController] HTTP-agnostic: the caller maps the backend's stable
/// error `code` to [userMessage] and [reason] (never the human message text).
class CallAuthorizationException implements Exception {
  const CallAuthorizationException(this.reason, this.userMessage,
      {this.retryable = false, this.opensAt});

  /// Stable backend code (`NOT_YET_OPEN`, `WINDOW_CLOSED`, `INVALID_STATE`,
  /// `NEEDS_REVIEW`, ...) or `NETWORK` / `SERVICE`.
  final String reason;
  final String userMessage;
  final bool retryable;

  /// For `NOT_YET_OPEN`: when the room opens, if the server said.
  final DateTime? opensAt;

  @override
  String toString() => 'CallAuthorizationException($reason)';
}
