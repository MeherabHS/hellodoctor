// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../l10n/app_localizations.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';

/// Bytes exist only in this route's memory, never in a generic image disk cache.
class ClinicalImageViewer extends StatefulWidget {
  const ClinicalImageViewer({super.key, required this.load, this.title});
  final Future<Uint8List> Function() load;

  /// Null shows "Clinical image" in the app's language.
  final String? title;
  @override
  State<ClinicalImageViewer> createState() => _ClinicalImageViewerState();
}

class _ClinicalImageViewerState extends State<ClinicalImageViewer> {
  late Future<Uint8List> _image;
  MemoryImage? _provider;
  @override
  void dispose() {
    _provider?.evict();
    _provider = null;
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _image = widget.load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(
          title: Text(
              widget.title ?? AppLocalizations.of(context).clinicalImageTitle)),
      body: SafeArea(
          child: FutureBuilder<Uint8List>(
              future: _image,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(AppLocalizations.of(context).clinicalImageOpenError),
                    TextButton(
                        onPressed: () => setState(() {
                              _image = widget.load()..ignore();
                            }),
                        child: const Text('Retry'))
                  ]));
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (_provider?.bytes != snapshot.data) {
                  _provider?.evict();
                  _provider = MemoryImage(snapshot.data!);
                }
                return InteractiveViewer(
                    maxScale: 6,
                    child: Center(
                        child:
                            Image(image: _provider!, gaplessPlayback: false)));
              })));
}
