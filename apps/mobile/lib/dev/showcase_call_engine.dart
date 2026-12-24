// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// The showcase's stand-in for the video service: it connects after a moment
// and draws the other person instead of showing a camera.

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/video/agora_engine.dart';

class ShowcaseCallEngine implements AgoraEngineAdapter {
  ShowcaseCallEngine({required this.other, this.picture});

  /// Who is on the other side, and a drawing of them when the app has one.
  final String other;
  final String? picture;

  VoidCallback? _joined;
  void Function(int)? _remoteJoined;
  void Function(CallConnectionState)? _state;
  Timer? _arrival;

  @override
  Future<void> initialize(String appId) async {}

  @override
  void setEventHandlers({
    required VoidCallback onJoinSuccess,
    required void Function(int remoteUid) onRemoteUserJoined,
    required void Function(int remoteUid) onRemoteUserLeft,
    required void Function(CallConnectionState state) onConnectionStateChanged,
    required VoidCallback onTokenWillExpire,
    required void Function(String reason) onError,
  }) {
    _joined = onJoinSuccess;
    _remoteJoined = onRemoteUserJoined;
    _state = onConnectionStateChanged;
  }

  @override
  Future<void> enableVideoAndStartPreview() async {}

  @override
  Future<void> joinChannel(
      {required String token,
      required String channelId,
      required int uid}) async {
    await Future<void>.delayed(const Duration(milliseconds: 900));
    _joined?.call();
    _state?.call(CallConnectionState.connected);
    _arrival = Timer(const Duration(seconds: 2), () => _remoteJoined?.call(7));
  }

  @override
  Future<void> leaveChannel() async => _arrival?.cancel();
  @override
  Future<void> muteLocalAudio(bool muted) async {}
  @override
  Future<void> muteLocalVideo(bool muted) async {}
  @override
  Future<void> switchCamera() async {}
  @override
  Future<void> renewToken(String token) async {}
  @override
  Future<void> release() async => _arrival?.cancel();

  @override
  Widget buildLocalPreview() => const ColoredBox(
      color: Color(0xFF3B5B63),
      child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.person_rounded, size: 56, color: Colors.white60),
        Text('You', style: TextStyle(color: Colors.white70, fontSize: 12)),
      ])));

  @override
  Widget buildRemoteView({required int remoteUid, required String channelId}) =>
      DecoratedBox(
        decoration: const BoxDecoration(
            gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF2F6F62), Color(0xFF0B2A24)])),
        child: Stack(fit: StackFit.expand, children: [
          if (picture != null)
            Align(
                alignment: const Alignment(0, .35),
                child: Image.asset(picture!, fit: BoxFit.fitWidth))
          else
            const Center(
                child: CircleAvatar(
                    radius: 84,
                    backgroundColor: Colors.white24,
                    child: Icon(Icons.person_rounded,
                        size: 120, color: Colors.white70))),
          Align(
            alignment: const Alignment(0, -.62),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(other,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              const Text('Demo call',
                  style: TextStyle(color: Colors.white70, fontSize: 14)),
            ]),
          ),
        ]),
      );
}
