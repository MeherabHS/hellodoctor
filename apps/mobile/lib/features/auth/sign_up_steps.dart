// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';

/// "Step N of 2", a two-part bar and the step's title, for the Doctor and Peer
/// Navigator sign-up (two screens like the Patient sign-up; product owner,
/// 2026-12-23: the account first, then the work details and the legal ticks).
class SignUpSteps extends StatelessWidget {
  const SignUpSteps({super.key, required this.step, required this.title});

  final int step;
  final String title;

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Step $step of 2',
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: DoctorTokens.primary)),
        const SizedBox(height: 8),
        ExcludeSemantics(
            child: Row(children: [
          for (var i = 1; i <= 2; i++) ...[
            if (i > 1) const SizedBox(width: 6),
            Expanded(
                child: Container(
                    height: 4,
                    decoration: BoxDecoration(
                        color: i <= step
                            ? DoctorTokens.primary
                            : DoctorTokens.fieldBorder,
                        borderRadius: BorderRadius.circular(2)))),
          ],
        ])),
        const SizedBox(height: 14),
        Text(title,
            style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: DoctorTokens.navy)),
      ]);
}
