// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/widgets/hold_to_confirm.dart';
import '../../core/theme/care_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/motion.dart';
import '../auth/auth_cubit.dart';

/// Confirmed scope (see the plan's Security-tab decision): Doctor Web itself
/// has no self-service password/MFA management today — only session info and
/// logout — so Flutter matches that exactly rather than inventing a mobile-
/// only security surface the backend doesn't support.
class SecuritySettingsPage extends StatelessWidget {
  const SecuritySettingsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Security')),
      body: ListView(
// Clear of Android's own buttons.
          padding: EdgeInsets.fromLTRB(
              18, 18, 18, 18 + MediaQuery.paddingOf(context).bottom),
          children: [
            Appear(
                child: GlassCard(
                    radius: 20,
                    padding: const EdgeInsets.all(18),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            GlassIconTile(Icons.lock_outline,
                                color: context.care.primaryInk),
                            const SizedBox(width: 14),
                            const Expanded(
                                child: Text('Current session',
                                    style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700))),
                          ]),
                          const SizedBox(height: 14),
                          Text(
                              'You are signed in on this device. Signing out ends this session; '
                              'sign back in with your email and password.',
                              style: TextStyle(
                                  height: 1.4, color: context.care.textSub)),
                          const SizedBox(height: 20),
                          FilledButton(
                              onPressed: () => confirmSignOut(context,
                                  () => context.read<AuthCubit>().logout()),
                              child: const Text('Log out')),
                        ]))),
          ]));
}
