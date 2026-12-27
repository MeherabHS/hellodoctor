// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../core/network/api_client.dart';
import '../../l10n/app_localizations.dart';
import 'account_onboarding_gate.dart';
import 'role_welcome_page.dart';

const _picture = 'assets/onboarding/peer.webp';

/// Shows [PeerOnboardingPage] instead of [child] the first time an approved
/// Peer Navigator account opens the app on this phone (first sign-in, or
/// first launch after approval). See [AccountOnboardingGate].
class PeerOnboardingGate extends StatelessWidget {
  const PeerOnboardingGate(
      {super.key,
      required this.store,
      required this.account,
      required this.child});
  final TokenStore store;
  final String? account;
  final Widget child;
  @override
  Widget build(BuildContext context) => AccountOnboardingGate(
      store: store,
      kind: 'peer',
      account: account,
      firstPicture: _picture,
      onboarding: (onDone) => PeerOnboardingPage(onDone: onDone),
      child: child);
}

/// The Peer Navigator's welcome: how to treat people, then free times,
/// requests and chats. The names are the ones of the peer app's own pages.
class PeerOnboardingPage extends StatelessWidget {
  const PeerOnboardingPage({super.key, required this.onDone});
  final VoidCallback onDone;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return RoleWelcomePage(
      picture: _picture,
      title: l.peerWelcomeTitle,
      body: l.peerWelcomeBody,
      points: [
        (
          icon: 'availability',
          title: l.peerWelcomeTimes,
          text: l.peerWelcomeTimesText
        ),
        (
          icon: 'appointments',
          title: l.peerWelcomeRequests,
          text: l.peerWelcomeRequestsText
        ),
        (
          icon: 'chats',
          title: l.peerWelcomeChats,
          text: l.peerWelcomeChatsText
        ),
      ],
      button: l.welcomeStart,
      buttonKey: const ValueKey('peer-onboarding-finish'),
      onDone: onDone,
    );
  }
}
