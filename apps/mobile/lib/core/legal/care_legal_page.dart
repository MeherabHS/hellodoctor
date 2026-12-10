// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import 'legal_links.dart';

/// "Legal & privacy" for a signed-in doctor or Peer Navigator: the public
/// documents they agreed to, and how to delete their account. Google Play
/// requires both to be reachable inside the app, not only at sign-up.
class CareLegalPage extends StatelessWidget {
  const CareLegalPage({super.key, required this.peer, this.onOpen});

  /// A Peer Navigator (otherwise a doctor).
  final bool peer;

  /// Replaces the browser launch (tests).
  final void Function(LegalWebPage page)? onOpen;

  void _open(LegalWebPage page) {
    final open = onOpen;
    if (open != null) {
      open(page);
    } else {
      openLegalWebPage(page);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Legal & privacy')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          for (final page in careLegalPages(peer: peer))
            ListTile(
              key: ValueKey('care-legal-${page.path}'),
              leading: const Icon(Icons.description_outlined),
              title: Text(page.title),
              subtitle: Text(page.displayUrl),
              trailing: const Icon(Icons.open_in_new_rounded, size: 20),
              onTap: () => _open(page),
            ),
          const Divider(height: 32),
          Text('Delete your account', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            'Send a deletion request from our website, using the email '
            'address and phone number on your account. We delete your '
            'account and personal data, except records the law requires us '
            'to keep, such as clinical records.',
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('care-delete-account'),
            onPressed: () => _open(accountDeletionPage),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('Request account deletion'),
          ),
        ],
      ),
    );
  }
}
