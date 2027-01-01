// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/device/picture_memory.dart';
import '../../core/media/camera_return.dart';
import '../../core/media/first_photo.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/photo_review.dart';
import 'auth_messages.dart';
import 'auth_scene.dart';

/// Step 1 of signing up: the profile picture, which can wait (product owner, 2027-01-02). The photo stays on the phone
/// until the account is signed in ([FirstPhoto]).
class FirstPhotoStep extends StatefulWidget {
  const FirstPhotoStep(
      {super.key,
      required this.api,
      required this.photo,
      required this.onPhoto,
      required this.onNext,
      this.pick});
  final ApiClient api;
  final ReviewedPhoto? photo;
  final ValueChanged<ReviewedPhoto?> onPhoto;

  /// Goes on, with a photo or without.
  final VoidCallback onNext;

  /// Replaces the camera and the gallery (tests).
  final Future<XFile?> Function(ImageSource source)? pick;
  @override
  State<FirstPhotoStep> createState() => _FirstPhotoStepState();
}

class _FirstPhotoStepState extends State<FirstPhotoStep> {
  static const _place = 'sign-up';
  late final _camera = CameraReturn(widget.api);
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.photo == null) unawaited(_findAgain());
  }

  /// The one chosen before, or taken while Android closed the app.
  Future<void> _findAgain() async {
    final before = await FirstPhoto.current?.chosen();
    if (!mounted) return;
    if (before != null) return widget.onPhoto(before);
    final taken = await _camera.collect(_place);
    if (mounted && taken.isNotEmpty) await _use(taken.last);
  }

  Future<void> _choose(ImageSource source) async {
    setState(() => _error = null);
    try {
      final file =
          await (widget.pick?.call(source) ?? _camera.pick(_place, source));
      if (file != null) await _use(file);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.code == cameraOff
          ? authL10n(context).profilePhotoPermissionDenied
          : e.userMessage);
    } catch (_) {
      if (mounted) {
        setState(() => _error = authL10n(context).signUpPhotoUnread);
      }
    }
  }

  Future<void> _use(XFile file) async {
    final bytes = await file.readAsBytes();
    try {
      await File(file.path).delete();
    } catch (_) {/* the phone clears it */}
    if (!mounted) return;
    final photo = await reviewPhoto(context, bytes);
    if (photo == null || !mounted) return;
    unawaited(FirstPhoto.current?.keep(photo));
    widget.onPhoto(photo);
  }

  void _remove() {
    unawaited(FirstPhoto.current?.remove());
    widget.onPhoto(null);
  }

  void _open() => showModalBottomSheet<void>(
      context: context,
      builder: (sheet) {
        Widget choice(IconData icon, String text, VoidCallback onTap,
                [Color? color]) =>
            ListTile(
                leading: Icon(icon, color: color),
                title: Text(text, style: TextStyle(color: color)),
                onTap: () {
                  Navigator.pop(sheet);
                  onTap();
                });
        final l = authL10n(context);
        return SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          choice(Icons.photo_camera_outlined, l.cameraButton,
              () => _choose(ImageSource.camera)),
          choice(Icons.photo_library_outlined, l.galleryButton,
              () => _choose(ImageSource.gallery)),
          if (widget.photo != null)
            choice(Icons.delete_outline, l.profilePhotoRemove, _remove,
                PatientTokens.danger),
        ]));
      });

  @override
  Widget build(BuildContext context) {
    final photo = widget.photo;
    final l = authL10n(context);
    const size = 148.0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 8),
      Center(
          child: Semantics(
              button: true,
              label: photo == null ? l.profilePhotoAdd : l.profilePhotoChange,
              excludeSemantics: true,
              onTap: _open,
              child: GestureDetector(
                  key: const ValueKey('first-photo'),
                  onTap: _open,
                  child: Stack(clipBehavior: Clip.none, children: [
                    CircleAvatar(
                        radius: size / 2,
                        backgroundColor: PatientTokens.primaryLight,
                        backgroundImage: photo == null
                            ? null
                            : SmallPhoto(photo.bytes,
                                size: size,
                                density:
                                    MediaQuery.devicePixelRatioOf(context)),
                        child: photo == null
                            ? const Icon(Icons.person,
                                size: 84, color: AuthColors.link)
                            : null),
                    Positioned(
                        right: -6,
                        bottom: -6,
                        child: Container(
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                                color: AuthColors.link,
                                shape: BoxShape.circle,
                                border:
                                    Border.all(color: Colors.white, width: 3)),
                            child: const Icon(Icons.photo_camera_rounded,
                                size: 20, color: Colors.white))),
                  ])))),
      if (_error != null)
        Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: PatientTokens.danger))),
      const SizedBox(height: 26),
      AuthPrimaryButton(
          label: photo == null ? l.profilePhotoAdd : l.continueButton,
          onPressed: photo == null ? _open : widget.onNext),
      const SizedBox(height: 6),
      TextButton(
          key: const ValueKey('first-photo-other'),
          onPressed: photo == null ? widget.onNext : _open,
          style: TextButton.styleFrom(
              minimumSize: const Size(48, 48),
              foregroundColor: AuthColors.link),
          child: Text(photo == null ? l.signUpPhotoSkip : l.profilePhotoChange,
              style: const TextStyle(
                  fontSize: 15.5, fontWeight: FontWeight.w700))),
    ]);
  }
}
