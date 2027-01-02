// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../theme/tokens.dart';

/// Above a list that is not the server's latest: [error], or, when the phone
/// is offline ([saved]), that this is the copy kept on it; and a retry.
class StaleNote extends StatelessWidget {
  const StaleNote(
      {super.key,
      required this.saved,
      required this.error,
      required this.onRetry});
  final bool saved;
  final String error;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Row(children: [
      if (saved) ...[
        const Icon(Icons.download_done_rounded,
            size: 18, color: PatientTokens.primaryDark),
        const SizedBox(width: 8),
      ],
      Expanded(
          child: Text(saved ? l.offlineSavedCopy : error,
              style: const TextStyle(
                  fontSize: 12.5, color: PatientTokens.textSub))),
      TextButton(onPressed: onRetry, child: Text(l.eduRetry)),
    ]);
  }
}
