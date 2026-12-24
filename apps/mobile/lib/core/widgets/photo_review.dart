// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../theme/care_colors.dart';

/// A photo the person checked before it is sent.
class ReviewedPhoto {
  const ReviewedPhoto(this.bytes, this.mimeType);
  final Uint8List bytes;
  final String mimeType;
}

/// Shows a picked photo full screen so the person can turn it before it is
/// sent (product owner, 2026-12-23: a photo could come out sideways). Returns
/// the photo to send, or null when they cancel. [position] and [total] label
/// one photo of several ("Photo 2 of 3").
Future<ReviewedPhoto?> reviewPhoto(
  BuildContext context,
  Uint8List bytes,
  String mimeType, {
  int position = 1,
  int total = 1,
}) =>
    Navigator.of(context).push<ReviewedPhoto>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => PhotoReviewPage(
          bytes: bytes, mimeType: mimeType, position: position, total: total),
    ));

/// [bytes] made upright (its EXIF orientation applied), turned
/// [quarterTurns] times clockwise and saved as JPEG, off the UI thread.
Future<Uint8List> turnPhoto(Uint8List bytes, int quarterTurns) =>
    compute(_turn, (bytes, quarterTurns));

Uint8List _turn((Uint8List, int) job) {
  final (bytes, quarterTurns) = job;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw const FormatException('Not an image.');
  final turned =
      img.copyRotate(img.bakeOrientation(decoded), angle: 90 * quarterTurns);
  return img.encodeJpg(turned, quality: 90);
}

class PhotoReviewPage extends StatefulWidget {
  const PhotoReviewPage({
    super.key,
    required this.bytes,
    required this.mimeType,
    this.position = 1,
    this.total = 1,
  });

  final Uint8List bytes;
  final String mimeType;
  final int position;
  final int total;

  @override
  State<PhotoReviewPage> createState() => _PhotoReviewPageState();
}

class _PhotoReviewPageState extends State<PhotoReviewPage> {
  int _turns = 0;
  bool _busy = false;
  String? _error;

  Future<void> _use() async {
    if (_busy) return;
    if (_turns == 0) {
      Navigator.of(context).pop(ReviewedPhoto(widget.bytes, widget.mimeType));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final turned = await turnPhoto(widget.bytes, _turns);
      if (!mounted) return;
      Navigator.of(context).pop(ReviewedPhoto(turned, 'image/jpeg'));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'This photo could not be turned. Please try again or choose '
            'another photo.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final several = widget.total > 1;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        titleTextStyle: Theme.of(context)
            .appBarTheme
            .titleTextStyle
            ?.copyWith(color: Colors.white),
        title: Text(several
            ? 'Photo ${widget.position} of ${widget.total}'
            : 'Check your photo'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: several ? 'Skip this photo' : 'Cancel',
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        child: Column(children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Text('Turn the photo until it is upright, then use it.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: 14)),
          ),
          Expanded(
            child: Center(
              child: RotatedBox(
                quarterTurns: _turns,
                child: Image.memory(
                  widget.bytes,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  // A photo the phone cannot show is still the person's to
                  // send or skip.
                  errorBuilder: (context, error, stackTrace) => const Icon(
                      Icons.broken_image_outlined,
                      color: Colors.white54,
                      size: 64),
                ),
              ),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Text(_error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Color(0xFFFFB4AB))),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('photo-review-rotate'),
                  onPressed: _busy
                      ? null
                      : () => setState(() => _turns = (_turns + 1) % 4),
                  icon: const Icon(Icons.rotate_right),
                  label: const Text('Rotate'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white54),
                    minimumSize: const Size.fromHeight(52),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('photo-review-use'),
                  onPressed: _busy ? null : _use,
                  style: FilledButton.styleFrom(
                    backgroundColor: context.care.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                  ),
                  child: _busy
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.4, color: Colors.white))
                      : const Text('Use photo'),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
