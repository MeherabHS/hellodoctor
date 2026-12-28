// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/legal/legal_links.dart';
import '../../../core/network/api_client.dart';
import '../../auth/auth_cubit.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/afya_widgets.dart';
import '../../../core/widgets/glass.dart';
import '../../../core/widgets/hold_to_confirm.dart';
import '../../../core/widgets/appear.dart';

/// The request types `POST /patients/me/data-requests` accepts.
const dataRequestTypeCodes = [
  'ACCESS',
  'CORRECTION',
  'DELETION',
  'WITHDRAWAL',
  'RESTRICTION',
  'PORTABILITY',
  'COMPLAINT',
];

/// A request type in the words a patient reads, in their language (bug audit
/// F8: this page was English only).
String dataRequestLabel(AppLocalizations l, Object? type) => switch (type) {
      'ACCESS' => l.dataReqAccess,
      'CORRECTION' => l.dataReqCorrection,
      'DELETION' => l.dataReqDeletion,
      'WITHDRAWAL' => l.dataReqWithdrawal,
      'RESTRICTION' => l.dataReqRestriction,
      'PORTABILITY' => l.dataReqPortability,
      'COMPLAINT' => l.dataReqComplaint,
      _ => '$type',
    };

/// A request's status in plain words (the server sends codes).
String dataRequestStatus(AppLocalizations l, Object? status) =>
    switch (status) {
      'SUBMITTED' => l.dataReqSubmitted,
      'IN_REVIEW' => l.dataReqInReview,
      'COMPLETED' => l.dataReqCompleted,
      'DECLINED' => l.dataReqDeclined,
      _ => '$status',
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

  String _submitLabel(AppLocalizations l) {
    if (busy) return l.dataRightsSubmitting;
    if (_deletion) return l.dataRightsRequestDeletion;
    return l.dataRightsSubmit;
  }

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
      setState(() => error = AppLocalizations.of(context).dataRightsTellUs);
      return;
    }
    if (!await _sure() || !mounted) return;
    setState(() {
      busy = true;
      error = null;
      sent = false;
    });
    try {
      // A retry after a lost answer is the same request, not a second one.
      await context.read<AuthCubit>().api.post('/patients/me/data-requests',
          idempotent: true, data: {'request_type': type, 'details': text});
      details.clear();
      if (mounted) setState(() => sent = true);
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.userMessage);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// The two requests that end the service are held the longest; the others
  /// are sent straight away.
  Future<bool> _sure() async {
    final l = AppLocalizations.of(context);
    final keep = MaterialLocalizations.of(context).cancelButtonLabel;
    return switch (type) {
      'DELETION' => confirmByHold(context,
          title: l.dataRightsDeleteTitle,
          message: l.dataRightsDeletionNote,
          holdLabel: l.dataRightsDeleteHold,
          keepLabel: keep,
          icon: Icons.delete_forever_outlined,
          time: HoldTime.long),
      'WITHDRAWAL' => confirmByHold(context,
          title: l.dataRightsWithdrawTitle,
          message: l.dataRightsWithdrawBody,
          holdLabel: l.dataRightsWithdrawHold,
          keepLabel: keep,
          icon: Icons.do_not_disturb_on_outlined,
          time: HoldTime.long),
      _ => true,
    };
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final l = AppLocalizations.of(context);
    const heading = TextStyle(fontWeight: FontWeight.bold, fontSize: 16);
    return Scaffold(
      appBar: AppBar(title: Text(l.dataRightsTitle)),
      body: Appear(
          child: ListView(
// Clear of Android's own buttons.
        padding: EdgeInsets.fromLTRB(
            20, 20, 20, 20 + MediaQuery.paddingOf(context).bottom),
        children: [
          Text(l.dataRightsDocuments, style: heading),
          const SizedBox(height: 4),
          LegalWebLinks(
            pages: patientAccountLegalPages,
            color: primary,
            onOpen: widget.onOpenPage,
          ),
          const Divider(height: 32),
          Text(l.dataRightsRequestsTitle, style: heading),
          const SizedBox(height: 8),
          Text(l.dataRightsIntro),
          const SizedBox(height: 18),
          DropdownButtonFormField<String>(
            key: const ValueKey('data-request-type'),
            initialValue: type,
            isExpanded: true,
            items: [
              for (final code in dataRequestTypeCodes)
                DropdownMenuItem(
                    value: code, child: Text(dataRequestLabel(l, code))),
            ],
            onChanged: (v) {
              if (v != null) setState(() => type = v);
            },
            decoration: InputDecoration(labelText: l.dataRightsWhatDoYouWant),
          ),
          if (_deletion)
            Padding(
              key: const ValueKey('data-request-deletion-note'),
              padding: const EdgeInsets.only(top: 12),
              child: Text(l.dataRightsDeletionNote),
            ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('data-request-details'),
            controller: details,
            maxLines: 5,
            maxLength: 2000,
            decoration: InputDecoration(
              labelText: _deletion
                  ? l.dataRightsAnythingElse
                  : l.dataRightsWhatDoYouNeed,
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('data-request-submit'),
            onPressed: busy ? null : _submit,
            child: Text(_submitLabel(l)),
          ),
          if (sent)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(l.dataRightsSent),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(error!, style: const TextStyle(color: Colors.red)),
            ),
          const SizedBox(height: 24),
          Text(l.dataRightsYourRequests, style: heading),
          for (final r in requests)
            ListTile(
              title: Text('${dataRequestLabel(l, r['request_type'])} · '
                  '${dataRequestStatus(l, r['status'])}'),
              subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r['details'].toString()),
                    if ('${r['response'] ?? ''}'.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(l.dataRightsOurAnswer('${r['response']}'),
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.onSurface,
                                fontWeight: FontWeight.w600)),
                      ),
                  ]),
            ),
          // Deleting the account lives here, one level below Profile: easy
          // to find (Google Play), hard to tap by accident (premium layer
          // P3, 2026-12-22). It opens this form with deletion chosen.
          if (!_deletion) ...[
            const Divider(height: 40),
            GlassCard(
              key: const ValueKey('privacy-delete-account'),
              tint: PatientTokens.urgentCard.withValues(alpha: .8),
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
                  child: Text(l.dataReqDeletion,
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
      )),
    );
  }
}
