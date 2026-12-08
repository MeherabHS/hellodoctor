import 'package:flutter/material.dart';
import '../../core/legal/legal_links.dart';
import '../../core/theme/tokens.dart';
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
          child: const Text('Close'),
        ),
      ],
    );
  }
}

/// "Terms and consent" on the Create account form: one tick per document,
/// each with its afyamkononi.app page(s) and a pop-up of the server's text.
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          children: [
            Icon(
              Icons.verified_user_outlined,
              size: 19,
              color: AuthColors.title,
            ),
            SizedBox(width: 8),
            Flexible(
              child: Text.rich(
                TextSpan(
                  text: 'Terms and consent',
                  children: [
                    TextSpan(
                      text: ' *',
                      style: TextStyle(
                        color: PatientTokens.danger,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AuthColors.title,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
          'Tick each document to confirm you have read and agree to it.',
          style: TextStyle(
            fontSize: 11.5,
            height: 1.35,
            color: AuthColors.body,
          ),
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
                child: const Text('Retry'),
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
            onOpenPage: onOpenPage,
          ),
      ],
    );
  }
}

/// One document: checkbox, "I have read and agree to the <title>.", then
/// "Read" (the pop-up) and the afyamkononi.app link(s) inside the same box.
class _LegalTick extends StatelessWidget {
  const _LegalTick({
    required this.doc,
    required this.checked,
    required this.enabled,
    required this.onChanged,
    required this.onRead,
    required this.onOpenPage,
  });
  final PatientLegalDocument doc;
  final bool checked, enabled;
  final ValueChanged<bool> onChanged;
  final VoidCallback onRead;
  final void Function(LegalWebPage page)? onOpenPage;

  @override
  Widget build(BuildContext context) {
    final label = Text.rich(
      TextSpan(
        text: 'I have read and agree to the ',
        children: [
          TextSpan(
            text: doc.title,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: AuthColors.title,
            ),
          ),
          const TextSpan(text: '.'),
        ],
      ),
      style: const TextStyle(
        fontSize: 13,
        height: 1.35,
        color: AuthColors.body,
      ),
    );
    final read = Semantics(
      button: true,
      label: 'Read ${doc.title}',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('patient-legal-read-${doc.type}'),
        onTap: onRead,
        borderRadius: BorderRadius.circular(6),
        child: const Padding(
          padding: EdgeInsets.symmetric(vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.description_outlined,
                size: 14,
                color: AuthColors.link,
              ),
              SizedBox(width: 4),
              Text(
                'Read',
                style: TextStyle(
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
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(2, 4, 12, 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .55),
        border: Border.all(
          color: checked ? AuthColors.link : AuthColors.fieldBorder,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            key: ValueKey('patient-legal-${doc.type}'),
            value: checked,
            activeColor: AuthColors.link,
            side: const BorderSide(color: AuthColors.body, width: 1.6),
            onChanged: enabled ? (v) => onChanged(v ?? false) : null,
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GestureDetector(
                    onTap: enabled ? () => onChanged(!checked) : null,
                    child: label,
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      read,
                      // The full public version on afyamkononi.app.
                      LegalWebLinks(
                        pages: legalWebPagesFor(doc.type),
                        color: AuthColors.link,
                        onOpen: onOpenPage,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
