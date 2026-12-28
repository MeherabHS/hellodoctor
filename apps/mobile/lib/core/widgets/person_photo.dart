// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../device/picture_memory.dart';
import '../cache/saved_photos.dart';
import '../network/api_client.dart';

/// Profile photos of people (the other side of a consultation or peer
/// session, or the signed-in peer), keyed by the API path that serves them.
///
/// Kept on the phone, encrypted, until sign-out ([SavedPhotos]; product
/// owner, 2026-12-24). A photo the other person changes or removes is noticed
/// by the background check of [SavedPhotos.recheckAfter].
class PersonPhotoCache {
  PersonPhotoCache._();

  /// Bumps whenever a photo is replaced or removed, so every avatar showing
  /// it rebuilds.
  static ValueNotifier<int> get changes => SavedPhotos.changes;

  /// The photo, when it is already in memory.
  static Uint8List? peek(String path) => SavedPhotos.peek(path);

  /// The photo from memory, the phone or the API. A 404 means "no photo"; any
  /// other failure is not remembered, so the next build retries.
  static Future<Uint8List?> load(ApiClient api, String path) async {
    try {
      return await SavedPhotos.load(path, () async {
        try {
          return await api.getBytes(path);
        } on ApiException catch (e) {
          if (e.status == 404) return null;
          rethrow;
        }
      });
    } catch (_) {
      return null;
    }
  }

  /// Records a photo the user just saved (or removed, with null).
  static void put(String path, Uint8List? bytes) =>
      SavedPhotos.put(path, bytes);
}

/// A person's saved photo, cropped to [shape], or [fallback] (their
/// initials) while it loads or when they have none.
class PersonPhoto extends StatefulWidget {
  const PersonPhoto({
    super.key,
    required this.api,
    required this.path,
    required this.size,
    required this.fallback,
    this.borderRadius,
    this.border,
  });

  final ApiClient api;

  /// The API path serving the photo, e.g.
  /// `/appointments/<id>/counterpart-photo`. Null shows [fallback] only.
  final String? path;
  final double size;
  final Widget fallback;

  /// Rounded square when set; a circle otherwise.
  final BorderRadius? borderRadius;
  final BoxBorder? border;

  @override
  State<PersonPhoto> createState() => _PersonPhotoState();
}

class _PersonPhotoState extends State<PersonPhoto> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    PersonPhotoCache.changes.addListener(_load);
    _load();
  }

  @override
  void didUpdateWidget(covariant PersonPhoto old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _load();
  }

  @override
  void dispose() {
    PersonPhotoCache.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final path = widget.path;
    if (path == null) {
      if (_bytes != null) setState(() => _bytes = null);
      return;
    }
    final cached = PersonPhotoCache.peek(path);
    if (cached != null || _bytes != null) {
      setState(() => _bytes = cached);
    }
    final bytes = await PersonPhotoCache.load(widget.api, path);
    if (!mounted || widget.path != path) return;
    if (!identical(bytes, _bytes)) setState(() => _bytes = bytes);
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) return widget.fallback;
    final radius = widget.borderRadius;
    return Container(
        key: const ValueKey('person-photo'),
        width: widget.size,
        height: widget.size,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
            shape: radius == null ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: radius,
            border: widget.border),
        child: Image(
            image: SmallPhoto(bytes,
                size: widget.size,
                density: MediaQuery.devicePixelRatioOf(context)),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            width: widget.size,
            height: widget.size,
            errorBuilder: (_, __, ___) => widget.fallback));
  }
}

/// API paths for [PersonPhoto].
String appointmentCounterpartPhotoPath(String appointmentId) =>
    '/appointments/$appointmentId/counterpart-photo';
String peerRequestCounterpartPhotoPath(String requestId) =>
    '/peer-requests/$requestId/counterpart-photo';
const ownPeerPhotoPath = '/peer/profile/photo';
