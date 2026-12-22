// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/theme/care_colors.dart';
import 'package:flutter/material.dart';
import '../../l10n/app_localizations.dart';
import '../../core/utils/time_format.dart';
import 'doctor_models.dart';

class ClinicalMessageBubble extends StatelessWidget {
  const ClinicalMessageBubble(
      {super.key,
      required this.message,
      required this.myUserId,
      this.receipt,
      this.onViewAttachment});
  final MessageDto message;
  final String? myUserId;

  /// Sent / Read ticks on the doctor's own messages (2026-11-17).
  final MessageReceipt? receipt;
  final VoidCallback? onViewAttachment;
  @override
  Widget build(BuildContext context) {
    final mine = myUserId != null && message.senderId == myUserId;
    final text = mine ? Colors.white : context.care.text;
    // Kenya display time; sender timestamps remain their authoritative UTC instants.
    final local = DateTime.tryParse(message.sentAt)
        ?.toUtc()
        .add(const Duration(hours: 3));
    final time = local == null ? '' : formatTime12h(local);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
          key: ValueKey('message-${message.id}'),
          constraints:
              BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .82),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              color: mine ? context.care.primary : context.care.surface,
              border: mine ? null : Border.all(color: context.care.border),
              borderRadius: BorderRadius.circular(12)),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (message.content.isNotEmpty)
                  Text(message.content,
                      style: TextStyle(color: text, height: 1.45)),
                if (message.attachmentId != null) ...[
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.description_outlined, color: text, size: 20),
                    const SizedBox(width: 8),
                    Flexible(
                        child: Text('Clinical image',
                            style: TextStyle(
                                color: text, fontWeight: FontWeight.w600)))
                  ]),
                  if (message.attachmentSize != null)
                    Text(
                        '${(message.attachmentSize! / 1024).toStringAsFixed(1)} KiB',
                        style: TextStyle(color: text)),
                  TextButton(
                      onPressed: onViewAttachment,
                      style: TextButton.styleFrom(
                          foregroundColor: text,
                          minimumSize: const Size(48, 48)),
                      child: const Text('View image')),
                ],
                const SizedBox(height: 4),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(time,
                      style: TextStyle(
                          fontSize: 11,
                          color: mine ? Colors.white70 : context.care.textSub)),
                  if (mine && receipt != null) ...[
                    const SizedBox(width: 4),
                    ReceiptTick(receipt: receipt!),
                  ],
                ]),
              ])),
    );
  }
}

/// Sending (in flight), sent (stored by the server), read (the patient has
/// read up to it).
enum MessageReceipt { sending, sent, read }

MessageReceipt receiptFor(String sentAt, DateTime? peerReadUpTo) {
  final at = DateTime.tryParse(sentAt)?.toUtc();
  return at != null && peerReadUpTo != null && !at.isAfter(peerReadUpTo)
      ? MessageReceipt.read
      : MessageReceipt.sent;
}

/// The delivery tick on the doctor's own message.
class ReceiptTick extends StatelessWidget {
  const ReceiptTick({super.key, required this.receipt});
  final MessageReceipt receipt;

  @override
  Widget build(BuildContext context) {
    // Falls back to English where no localizations are installed.
    final l10n = Localizations.of<AppLocalizations>(context, AppLocalizations);
    final (icon, color, label) = switch (receipt) {
      MessageReceipt.sending => (
          Icons.schedule_rounded,
          Colors.white70,
          l10n?.chatReceiptSending ?? 'Sending'
        ),
      MessageReceipt.sent => (
          Icons.done_rounded,
          Colors.white70,
          l10n?.chatReceiptSent ?? 'Sent'
        ),
      MessageReceipt.read => (
          Icons.done_all_rounded,
          // Light mint on the green bubble in both themes (dark mode used a
          // dark green: 1.8:1, bug audit Care L4; now 4.1:1).
          const Color(0xFFB9F6CA),
          l10n?.chatReceiptRead ?? 'Read'
        ),
    };
    return Semantics(
      label: label,
      child:
          Icon(icon, size: 15, color: color, key: ValueKey('receipt-$receipt')),
    );
  }
}
