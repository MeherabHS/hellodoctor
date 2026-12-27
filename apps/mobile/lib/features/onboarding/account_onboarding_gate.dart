// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/network/api_client.dart';
import '../../core/theme/care_theme.dart';
import '../../core/widgets/care_splash.dart';
import '../../core/widgets/ready_artwork.dart';

/// Key of the "this account has finished or skipped onboarding on this
/// phone" flag. [kind] is `doctor` or `peer`; [account] identifies the
/// signed-in account. [SecureTokenStore.clear] keeps every key starting
/// with [keptOnSignOutPrefix], so signing out does not show onboarding again.
String onboardingSeenKey(String kind, String account) =>
    '$keptOnSignOutPrefix$kind:$account';

/// Shows [onboarding] instead of [child] the first time an approved account
/// opens the app on this phone (first sign-in, or first launch after the
/// account is approved).
///
/// The access token says who this is before the profile is here, so a
/// returning user gets [child] straight away. For anyone else the opening
/// screen stays until it is known whether the onboarding is due: [child] used
/// to flash up first (2026-12-26). A storage error counts as "already seen".
class AccountOnboardingGate extends StatefulWidget {
  /// Whether an onboarding is on screen: null while the gate has not
  /// decided yet (profile or flag still loading). Prompts that would
  /// otherwise cover it (the battery-optimisation dialog) wait for
  /// [whenHidden].
  static final showing = ValueNotifier<bool?>(null);

  /// Completes once a gate has decided and no onboarding is on screen.
  static Future<void> whenHidden() {
    if (showing.value == false) return Future<void>.value();
    final done = Completer<void>();
    void listener() {
      if (showing.value == false && !done.isCompleted) {
        showing.removeListener(listener);
        done.complete();
      }
    }

    showing.addListener(listener);
    return done.future;
  }

  const AccountOnboardingGate(
      {super.key,
      required this.store,
      required this.kind,
      required this.account,
      this.loading = false,
      required this.firstPicture,
      required this.onboarding,
      required this.child});
  final TokenStore store;
  final String kind;

  /// Null until the account's profile has loaded.
  final String? account;

  /// The profile is still on its way. When it could not be loaded, [child]
  /// says so.
  final bool loading;

  /// The picture on the first slide: it comes in with the words.
  final String firstPicture;
  final Widget Function(VoidCallback onDone) onboarding;
  final Widget child;
  @override
  State<AccountOnboardingGate> createState() => _AccountOnboardingGateState();
}

class _AccountOnboardingGateState extends State<AccountOnboardingGate> {
  bool? _seen;

  /// Whether the signed-in user has finished it, going by the token alone;
  /// null until that has been read.
  bool? _returning;

  @override
  void initState() {
    super.initState();
    AccountOnboardingGate.showing.value = null;
    _check();
  }

  @override
  void didUpdateWidget(AccountOnboardingGate old) {
    super.didUpdateWidget(old);
    if (old.account != widget.account || old.kind != widget.kind) {
      _seen = null;
      _check();
    }
  }

  Future<void> _check() async {
    final account = widget.account;
    var seen = true;
    try {
      final user = account ??
          tokenClaims(await widget.store.read('access_token'))?['user_id'];
      if (user is String) {
        seen = await widget.store.read(onboardingSeenKey(widget.kind, user)) !=
            null;
      }
    } catch (_) {/* counts as seen */}
    if (account != null) {
      if (!seen && mounted) {
        await readyArtwork(context, folders: [widget.firstPicture], dark: false)
            .timeout(const Duration(milliseconds: 300), onTimeout: () {});
      }
      return _set(account, seen);
    }
    if (mounted) setState(() => _returning = seen);
  }

  void _set(String account, bool seen) {
    if (mounted && account == widget.account) {
      setState(() => _seen = seen);
      AccountOnboardingGate.showing.value = !seen;
    }
  }

  @override
  void dispose() {
    if (AccountOnboardingGate.showing.value != false) {
      AccountOnboardingGate.showing.value = false;
    }
    super.dispose();
  }

  Future<void> _finish() async {
    final account = widget.account;
    if (account == null) return;
    _set(account, true);
    try {
      await widget.store.write(onboardingSeenKey(widget.kind, account), '1');
    } catch (_) {/* shown again next launch at worst */}
  }

  @override
  Widget build(BuildContext context) {
    // Onboarding stays light whatever the Appearance choice.
    if (_seen == false) {
      return CareLightOnly(child: widget.onboarding(_finish));
    }
    if (_seen == true || _returning == true) return widget.child;
    if (_returning == null) return const CareSplash();
    return widget.account != null || widget.loading
        ? const CareSplash(restoring: false)
        : widget.child;
  }
}
