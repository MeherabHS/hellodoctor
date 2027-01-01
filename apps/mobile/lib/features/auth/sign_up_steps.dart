// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';

/// "Step N of 3", a three-part bar, the step's title and a short polite line
/// under it (like the Patient sign-up), for the Doctor and Peer
/// Navigator sign-up (as the Patient sign-up; product owner, 2026-12-23: the
/// account first, then the work details and the legal ticks; 2027-01-02: the
/// profile picture before both).
class SignUpSteps extends StatelessWidget {
  const SignUpSteps(
      {super.key, required this.step, required this.title, this.body});

  final int step;
  final String title;
  final String? body;

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Step $step of 3',
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: DoctorTokens.primary)),
        const SizedBox(height: 8),
        ExcludeSemantics(
            child: Row(children: [
          for (var i = 1; i <= 3; i++) ...[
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
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: DoctorTokens.navy)),
        if (body != null) ...[
          const SizedBox(height: 6),
          Text(body!,
              style: const TextStyle(
                  fontSize: 14.5, height: 1.4, color: DoctorTokens.slate)),
        ],
      ]);
}
