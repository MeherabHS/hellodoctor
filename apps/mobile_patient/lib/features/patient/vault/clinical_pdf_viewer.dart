// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/widgets/black_app_bar.dart';
import '../../../l10n/app_localizations.dart';
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';

/// Remediation E2: in-app clinical PDF viewer — opens a lab-report or
/// prescription PDF from the Health Vault without ever handing its bytes to
/// an external application via `launchUrl`.
///
/// `pdfx` (verified directly against its published source,
/// https://github.com/ScerIO/packages.flutter, package version 2.11.0) opens
/// a document straight from an in-memory `Uint8List` via
/// `PdfDocument.openData` and renders each page to an in-memory raster image
/// via pdfium over a platform channel (`PdfPage.render`) — neither call
/// writes a temporary file to disk; the rendered page image is just another
/// `ImageProvider` held in Flutter's own in-memory image cache for this
/// route's lifetime, the same category of in-memory-only caching already
/// accepted for this app's existing `Image.network`-based image viewer. Only
/// the page on screen and its neighbours are kept there, and none after
/// closing, so a long document does not use up the phone's memory. The
/// resolved native document handle is explicitly closed in [dispose] (and
/// before retrying), since `PdfController.dispose()` alone does not release
/// it.
class ClinicalPdfViewer extends StatefulWidget {
  const ClinicalPdfViewer({super.key, required this.load, required this.title});

  /// Mints a fresh, single-use download grant and returns the document
  /// bytes. Called once on open and again on every retry — never reused,
  /// since the underlying grant is one-time.
  final Future<Uint8List> Function() load;
  final String title;

  /// Sharp when zoomed, but never larger than a stored photo (2000 px): a
  /// scanned poster-size page would otherwise take over 100 MB.
  static const _longestSide = 2000.0;

  @visibleForTesting
  static double scaleFor(double width, double height) =>
      min(2, _longestSide / max(width, height));

  @override
  State<ClinicalPdfViewer> createState() => _ClinicalPdfViewerState();
}

class _ClinicalPdfViewerState extends State<ClinicalPdfViewer> {
  late PdfController _controller;
  PdfDocument? _openDocument;
  String? _documentError;

  @override
  void initState() {
    super.initState();
    _controller = _newController();
  }

  /// Which controller is current: a document that opens for an older one
  /// (after a retry) or after the viewer closed is closed at once, so its
  /// native handle is not left open (bug audit F28).
  int _generation = 0;

  PdfController _newController() {
    final generation = ++_generation;
    final documentFuture = PdfDocument.openData(widget.load());
    // Fire-and-forget capture of the resolved document purely so dispose()
    // can close it; a failed open leaves this null and there is nothing to
    // close. The `catchError` here only prevents an "unhandled future"
    // warning — the real error still surfaces to the UI via
    // PdfView.onDocumentError.
    documentFuture.then((doc) {
      if (!mounted || generation != _generation) {
        doc.close();
      } else {
        _openDocument = doc;
      }
    }).catchError((_) {});
    return PdfController(document: documentFuture);
  }

  static Future<PdfPageImage?> _render(PdfPage page) {
    final scale = ClinicalPdfViewer.scaleFor(page.width, page.height);
    return page.render(
        width: page.width * scale,
        height: page.height * scale,
        format: PdfPageImageFormat.jpeg,
        backgroundColor: '#ffffff');
  }

  /// Drops the pictures of all pages except [shown] and the ones beside it.
  void _forgetPages({int? shown}) {
    final document = _openDocument;
    if (document == null) return;
    for (var i = 0; i < document.pagesCount; i++) {
      if (shown != null && (i - shown).abs() <= 1) continue;
      // Found by document and page number; the picture itself is not used.
      PdfPageImageProvider(Completer<PdfPageImage>().future, i, document.id)
          .evict();
    }
  }

  void _retry() {
    _forgetPages();
    _openDocument?.close();
    _openDocument = null;
    _controller.dispose();
    setState(() {
      _documentError = null;
      _controller = _newController();
    });
  }

  @override
  void dispose() {
    _forgetPages();
    _openDocument?.close();
    _controller.dispose();
    super.dispose();
  }

  Widget _errorView(String message) => Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white))),
        const SizedBox(height: 8),
        TextButton(
            onPressed: _retry,
            child: Text(AppLocalizations.of(context).retryButton,
                style: const TextStyle(color: Colors.white)))
      ]));

  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: Colors.black,
      appBar: blackAppBar(title: widget.title),
      body: SafeArea(
          child: _documentError != null
              ? _errorView(_documentError!)
              : PdfView(
                  key: ValueKey(_controller),
                  controller: _controller,
                  renderer: _render,
                  onPageChanged: (page) => _forgetPages(shown: page - 1),
                  onDocumentError: (_) {
                    if (!mounted) return;
                    setState(() => _documentError =
                        AppLocalizations.of(context).vaultOpenError);
                  },
                  builders: PdfViewBuilders<DefaultBuilderOptions>(
                    options: const DefaultBuilderOptions(),
                    documentLoaderBuilder: (_) => const Center(
                        child: CircularProgressIndicator(color: Colors.white)),
                    pageLoaderBuilder: (_) => const Center(
                        child: CircularProgressIndicator(color: Colors.white)),
                    errorBuilder: (_, __) =>
                        _errorView(AppLocalizations.of(context).vaultOpenError),
                  ),
                )));
}
