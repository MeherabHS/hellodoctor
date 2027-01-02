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
  Uint8List bytes, {
  int position = 1,
  int total = 1,
}) =>
    Navigator.of(context).push<ReviewedPhoto>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) =>
          PhotoReviewPage(bytes: bytes, position: position, total: total),
    ));

/// What a picture is, by its first bytes; null when it is not one the server
/// takes. Never by its name: Android's picker saves a screenshot again as a
/// JPEG and keeps the name `.png`, and the server refused such a photo every
/// time (edge cases 2027-01-01, EC-27 and EC-43).
String? photoType(Uint8List bytes) {
  bool starts(List<int> with_) =>
      bytes.length >= with_.length &&
      [for (var i = 0; i < with_.length; i++) bytes[i] == with_[i]]
          .every((same) => same);
  if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (starts(const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  return null;
}

/// The most the server keeps of a photo (`MAX_PRESCRIPTION_IMAGE_BYTES` and
/// `MAX_IMAGE_DIMENSION`). Anything above that is thrown away on arrival, so
/// it is not sent: on a slow connection it only makes the photo fail.
const int kPhotoSendBytes = 600 * 1024;
const int kPhotoSendSide = 2000;

/// [bytes] made upright (its EXIF orientation applied), turned
/// [quarterTurns] times clockwise and saved as a JPEG that fits
/// [kPhotoSendBytes] unless that would make it hard to read, off the UI
/// thread.
Future<Uint8List> turnPhoto(Uint8List bytes, int quarterTurns) =>
    compute(_turn, (bytes, quarterTurns));

/// The photo [bytes] as it is sent: unchanged when it is small enough already,
/// or when this phone cannot read it (the server then decides). Any other kind
/// of picture becomes a JPEG; throws when that is not possible.
Future<ReviewedPhoto> photoToSend(Uint8List bytes) async {
  final type = photoType(bytes);
  if (type == null) {
    return ReviewedPhoto(await turnPhoto(bytes, 0), 'image/jpeg');
  }
  final asPicked = ReviewedPhoto(bytes, type);
  if (bytes.length <= kPhotoSendBytes) return asPicked;
  try {
    final smaller = await turnPhoto(bytes, 0);
    return smaller.length < bytes.length
        ? ReviewedPhoto(smaller, 'image/jpeg')
        : asPicked;
  } catch (_) {
    return asPicked;
  }
}

Uint8List _turn((Uint8List, int) job) {
  final (bytes, quarterTurns) = job;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw const FormatException('Not an image.');
  var photo = img.bakeOrientation(decoded);
  if (photo.width > kPhotoSendSide || photo.height > kPhotoSendSide) {
    final wide = photo.width >= photo.height;
    photo = img.copyResize(photo,
        width: wide ? kPhotoSendSide : null,
        height: wide ? null : kPhotoSendSide,
        interpolation: img.Interpolation.average);
  }
  if (quarterTurns % 4 != 0) {
    photo = img.copyRotate(photo, angle: 90 * quarterTurns);
  }
  // Never below 60: handwriting has to stay readable. The server makes the
  // rare photo that is still larger fit.
  var saved = img.encodeJpg(photo, quality: 90);
  for (var quality = 80;
      saved.length > kPhotoSendBytes && quality >= 60;
      quality -= 10) {
    saved = img.encodeJpg(photo, quality: quality);
  }
  return saved;
}

class PhotoReviewPage extends StatefulWidget {
  const PhotoReviewPage({
    super.key,
    required this.bytes,
    this.position = 1,
    this.total = 1,
  });

  final Uint8List bytes;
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
    final type = photoType(widget.bytes);
    if (_turns == 0 && type != null && widget.bytes.length <= kPhotoSendBytes) {
      Navigator.of(context).pop(ReviewedPhoto(widget.bytes, type));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final photo = _turns == 0
          ? await photoToSend(widget.bytes)
          : ReviewedPhoto(await turnPhoto(widget.bytes, _turns), 'image/jpeg');
      if (!mounted) return;
      Navigator.of(context).pop(photo);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'This photo could not be used. Please try again or choose '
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
