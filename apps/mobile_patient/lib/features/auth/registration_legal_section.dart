// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import '../../core/legal/legal_links.dart';
import '../../core/theme/tokens.dart';
import 'auth_messages.dart';
import 'auth_scene.dart';

/// A Patient sign-up document from `GET /legal/documents`: the versioned
/// text the server records when the account is created.
class PatientLegalDocument {
  const PatientLegalDocument({
    required this.type,
    required this.version,
    required this.title,
    required this.body,
  });
  final String type, version, title, body;

  /// The `accepted_documents` entry sent when the account is created.
  Map<String, String> get acceptance => {'type': type, 'version': version};

  /// What a tick records: a newer version of the same document is unticked.
  String get key => '$type@$version';
}

/// The current Patient documents in a `GET /legal/documents` payload, in
/// server order. Every one of them must be ticked at sign-up; the server
/// checks the same set again when it creates the account.
List<PatientLegalDocument> patientLegalDocuments(Object? data) {
  final rows = data is List ? data : const [];
  return [
    for (final d in rows.whereType<Map>())
      if (d['document_type'].toString().startsWith('PATIENT_'))
        PatientLegalDocument(
          type: d['document_type'].toString(),
          version: d['version'].toString(),
          title: d['title'].toString(),
          body: d['body']?.toString() ?? '',
        ),
  ];
}

/// The server's text in a pop-up, with its full public version on
/// afyamkononi.app linked right under it (same as the Care app forms).
class PatientLegalDialog extends StatelessWidget {
  const PatientLegalDialog({super.key, required this.doc, this.onOpenPage});
  final PatientLegalDocument doc;

  /// Replaces the browser launch for a legal page (tests).
  final void Function(LegalWebPage page)? onOpenPage;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(doc.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(doc.body, style: const TextStyle(height: 1.45)),
            const SizedBox(height: 14),
            LegalWebLinks(
              pages: legalWebPagesFor(doc.type),
              color: AuthColors.link,
              onOpen: onOpenPage,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(authL10n(context).legalClose),
        ),
      ],
    );
  }
}

/// "Terms and consent" on the Create account form: one tick per document,
/// each with a pop-up of the server's text and its afyamkononi.app page(s).
class RegistrationLegalSection extends StatelessWidget {
  const RegistrationLegalSection({
    super.key,
    required this.documents,
    required this.loadError,
    required this.accepted,
    required this.enabled,
    required this.onChanged,
    required this.onRetry,
    this.onOpenPage,
  });

  /// Null while loading or after a failed load.
  final List<PatientLegalDocument>? documents;
  final String? loadError;

  /// [PatientLegalDocument.key]s of the ticked documents.
  final Set<String> accepted;
  final bool enabled;
  final void Function(String key, bool accepted) onChanged;
  final VoidCallback onRetry;

  /// Replaces the browser launch for a legal page (tests).
  final void Function(LegalWebPage page)? onOpenPage;

  void _read(BuildContext context, PatientLegalDocument doc) {
    showDialog<void>(
      context: context,
      builder: (_) => PatientLegalDialog(doc: doc, onOpenPage: onOpenPage),
    );
  }

  @override
  Widget build(BuildContext context) {
    final docs = documents;
    final error = loadError;
    final l = authL10n(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.verified_user_outlined,
              size: 19,
              color: AuthColors.title,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text.rich(
                TextSpan(
                  text: l.legalTermsTitle,
                  children: const [
                    TextSpan(
                      text: ' *',
                      style: TextStyle(
                        color: PatientTokens.danger,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AuthColors.title,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (docs == null && error == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: LinearProgressIndicator(
              minHeight: 2,
              color: AuthColors.link,
            ),
          ),
        if (docs == null && error != null)
          Row(
            children: [
              Expanded(
                child: Text(
                  error,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: PatientTokens.danger,
                  ),
                ),
              ),
              TextButton(
                onPressed: enabled ? onRetry : null,
                child: Text(l.retryButton),
              ),
            ],
          ),
        for (final doc in docs ?? const <PatientLegalDocument>[])
          _LegalTick(
            doc: doc,
            checked: accepted.contains(doc.key),
            enabled: enabled,
            onChanged: (value) => onChanged(doc.key, value),
            onRead: () => _read(context, doc),
          ),
      ],
    );
  }
}

/// One document in a compact box: checkbox, then one paragraph holding
/// "I have read and agree to the <title>." and "Read" (the pop-up, which
/// holds the afyamkononi.app link(s)). Tapping the sentence ticks or unticks it.
class _LegalTick extends StatelessWidget {
  const _LegalTick({
    required this.doc,
    required this.checked,
    required this.enabled,
    required this.onChanged,
    required this.onRead,
  });
  final PatientLegalDocument doc;
  final bool checked, enabled;
  final ValueChanged<bool> onChanged;
  final VoidCallback onRead;

  @override
  Widget build(BuildContext context) {
    final read = Semantics(
      button: true,
      label: authL10n(context).legalReadDocument(doc.title),
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('patient-legal-read-${doc.type}'),
        onTap: onRead,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.description_outlined,
                size: 14,
                color: AuthColors.link,
              ),
              const SizedBox(width: 4),
              Text(
                authL10n(context).legalRead,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AuthColors.link,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final sentence = Text.rich(
      TextSpan(
        text: authL10n(context).legalAgreeLead,
        children: [
          TextSpan(
            text: doc.title,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: AuthColors.title,
            ),
          ),
          const TextSpan(text: '.  '),
          // The afyamkononi.app link(s) are inside the Read pop-up only.
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: read,
          ),
        ],
      ),
      style: const TextStyle(
        fontSize: 13,
        height: 1.4,
        color: AuthColors.body,
      ),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(0, 2, 10, 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .55),
        border: Border.all(
          color: checked ? AuthColors.link : AuthColors.fieldBorder,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            key: ValueKey('patient-legal-${doc.type}'),
            value: checked,
            visualDensity: VisualDensity.compact,
            activeColor: AuthColors.link,
            side: const BorderSide(color: AuthColors.body, width: 1.6),
            onChanged: enabled ? (v) => onChanged(v ?? false) : null,
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: GestureDetector(
                onTap: enabled ? () => onChanged(!checked) : null,
                child: sentence,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
