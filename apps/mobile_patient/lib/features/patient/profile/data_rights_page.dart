// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/legal/legal_links.dart';
import '../../../core/network/api_client.dart';
import '../../auth/auth_cubit.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/afya_widgets.dart';
import '../../../core/widgets/glass.dart';

/// The request types `POST /patients/me/data-requests` accepts, in the words
/// a patient reads.
const dataRequestTypes = {
  'ACCESS': 'Get a copy of my data',
  'CORRECTION': 'Correct my data',
  'DELETION': 'Delete my account',
  'WITHDRAWAL': 'Withdraw my consent',
  'RESTRICTION': 'Limit how my data is used',
  'PORTABILITY': 'Move my data to another provider',
  'COMPLAINT': 'Make a privacy complaint',
};

/// Sent when a deletion request is submitted without extra details (the
/// server requires some text).
const defaultDeletionDetails =
    'Please delete my AfyaMkononi account and personal data.';

/// "Legal & your data": the documents the patient agreed to, and requests
/// under the Kenya Data Protection Act, including deleting the account
/// (Google Play: both reachable inside the app).
class DataRightsPage extends StatefulWidget {
  const DataRightsPage(
      {super.key, this.initialType = 'ACCESS', this.onOpenPage});

  /// The request type selected when the page opens.
  final String initialType;

  /// Replaces the browser launch for a legal page (tests).
  final void Function(LegalWebPage page)? onOpenPage;

  @override
  State<DataRightsPage> createState() => _DataRightsPageState();
}

class _DataRightsPageState extends State<DataRightsPage> {
  late String type = widget.initialType;
  final details = TextEditingController();
  List<Map<String, dynamic>> requests = [];
  String? error;
  bool busy = false;
  bool sent = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    details.dispose();
    super.dispose();
  }

  bool get _deletion => type == 'DELETION';

  String get _submitLabel {
    if (busy) return 'Submitting…';
    if (_deletion) return 'Request account deletion';
    return 'Submit request';
  }

  static String _label(Object? type) => dataRequestTypes[type] ?? '$type';

  Future<void> _load() async {
    try {
      final r =
          await context.read<AuthCubit>().api.get('/patients/me/data-requests');
      if (mounted) {
        setState(() => requests = (r.data['data'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList());
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.userMessage);
    }
  }

  Future<void> _submit() async {
    var text = details.text.trim();
    if (text.isEmpty && _deletion) text = defaultDeletionDetails;
    if (text.isEmpty) {
      setState(() => error = 'Tell us what you need.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
      sent = false;
    });
    try {
      await context.read<AuthCubit>().api.post('/patients/me/data-requests',
          data: {'request_type': type, 'details': text});
      details.clear();
      if (mounted) setState(() => sent = true);
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.userMessage);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    const heading = TextStyle(fontWeight: FontWeight.bold, fontSize: 16);
    return Scaffold(
      appBar: AppBar(title: const Text('Legal & your data')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text('Your documents', style: heading),
          const SizedBox(height: 4),
          LegalWebLinks(
            pages: patientAccountLegalPages,
            color: primary,
            onOpen: widget.onOpenPage,
          ),
          const Divider(height: 32),
          const Text('Your data requests', style: heading),
          const SizedBox(height: 8),
          const Text(
            'Ask for a copy of your data, a correction, deletion of your '
            'account, or a privacy review. Requests are assessed under Kenyan '
            'law and medical-record retention rules.',
          ),
          const SizedBox(height: 18),
          DropdownButtonFormField<String>(
            key: const ValueKey('data-request-type'),
            initialValue: type,
            isExpanded: true,
            items: [
              for (final e in dataRequestTypes.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) {
              if (v != null) setState(() => type = v);
            },
            decoration: const InputDecoration(labelText: 'What do you want?'),
          ),
          if (_deletion)
            const Padding(
              key: ValueKey('data-request-deletion-note'),
              padding: EdgeInsets.only(top: 12),
              child: Text(
                'We delete your account and personal data, except records '
                'Kenyan law requires us to keep, such as consultation and '
                'prescription records. You can also ask from our website '
                'without the app: afyamkononi.app/account-deletion.',
              ),
            ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('data-request-details'),
            controller: details,
            maxLines: 5,
            maxLength: 2000,
            decoration: InputDecoration(
              labelText: _deletion
                  ? 'Anything we should know? (optional)'
                  : 'What do you need?',
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('data-request-submit'),
            onPressed: busy ? null : _submit,
            child: Text(_submitLabel),
          ),
          if (sent)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('Request sent. You can follow it below.'),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(error!, style: const TextStyle(color: Colors.red)),
            ),
          const SizedBox(height: 24),
          const Text('Your requests', style: heading),
          for (final r in requests)
            ListTile(
              title: Text('${_label(r['request_type'])} · ${r['status']}'),
              subtitle: Text(r['details'].toString()),
              isThreeLine: true,
            ),
          // Deleting the account lives here, one level below Profile: easy
          // to find (Google Play), hard to tap by accident (premium layer
          // P3, 2026-12-22). It opens this form with deletion chosen.
          if (!_deletion) ...[
            const Divider(height: 40),
            GlassCard(
              key: const ValueKey('privacy-delete-account'),
              tint: PatientTokens.urgentCard.withValues(alpha: .8),
              radius: 16,
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              onTap: () => Navigator.of(context).pushReplacement(
                  MaterialPageRoute(
                      builder: (_) => DataRightsPage(
                          initialType: 'DELETION',
                          onOpenPage: widget.onOpenPage))),
              child: Row(children: [
                const AfyaIconTile(
                    icon: Icons.delete_outline_rounded,
                    color: PatientTokens.urgentIcon,
                    background: PatientTokens.urgentCard,
                    size: 42,
                    square: true),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(dataRequestTypes['DELETION']!,
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: PatientTokens.roseText)),
                ),
                const Icon(Icons.chevron_right_rounded,
                    color: PatientTokens.navInactive),
              ]),
            ),
          ],
        ],
      ),
    );
  }
}
