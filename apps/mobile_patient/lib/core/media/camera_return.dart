// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:image_picker/image_picker.dart';

import '../l10n/app_words.dart';
import '../network/api_client.dart';

/// [ApiException.code] when the phone does not let this app use the camera.
const cameraOff = 'CAMERA_OFF';

/// On a phone with little memory Android may close this app while its camera is
/// open. The photo then waits in the picker plugin, and nothing says what it
/// was taken for. This notes the place (one consultation or chat) before the camera
/// opens, so only that place gets the photo, and only for [_keep].
class CameraReturn {
  CameraReturn(this._api,
      {Future<List<XFile>> Function()? waiting, DateTime Function()? now})
      : _waiting = waiting ?? _fromPicker,
        _now = now ?? DateTime.now;
  final ApiClient _api;
  final Future<List<XFile>> Function() _waiting;
  final DateTime Function() _now;

  /// Part of the session: signing out clears it.
  static const _key = 'camera_open_for';
  static const _keep = Duration(minutes: 30);

  static Future<List<XFile>> _fromPicker() async {
    if (defaultTargetPlatform != TargetPlatform.android) return const [];
    return (await ImagePicker().retrieveLostData()).files ?? const [];
  }

  /// A photo for [place] from the camera or the gallery. After two refusals
  /// Android no longer asks, and the camera button did nothing at all (edge
  /// cases 2027-01-01, EC-24): an [ApiException] says what can be done.
  Future<XFile?> pick(String place, ImageSource source) async {
    final camera = source == ImageSource.camera;
    if (camera) unawaited(opening(place));
    try {
      return await ImagePicker().pickImage(
          source: source, imageQuality: 85, maxWidth: 2000, maxHeight: 2000);
    } on PlatformException catch (e) {
      if (!e.code.startsWith('camera_access_denied')) rethrow;
      throw ApiException(
          422,
          say((t) => t.profilePhotoPermissionDenied,
              "Camera access is off. Allow it in the phone's settings, or choose a photo from your gallery."),
          code: cameraOff);
    } finally {
      if (camera) unawaited(closed());
    }
  }

  /// Right before the camera opens for [place]; it does not wait for this.
  /// Whatever still waits belongs to something else, so it goes.
  Future<void> opening(String place) async {
    final noted = _note('$place|${_now().millisecondsSinceEpoch}');
    try {
      for (final old in await _waiting()) {
        await File(old.path).delete();
      }
    } catch (_) {/* nothing waits, or not on this phone */}
    await noted;
  }

  /// The camera came back to the app that opened it.
  Future<void> closed() => _note('');

  /// The photos taken for [place] before the app was closed; mostly none.
  Future<List<XFile>> collect(String place) async {
    try {
      final note = (await _api.read(_key) ?? '').split('|');
      if (note.length != 2 || note.first != place) return const [];
      await _note('');
      final opened = DateTime.fromMillisecondsSinceEpoch(int.parse(note.last));
      if (_now().difference(opened).abs() > _keep) return const [];
      return await _waiting();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _note(String text) async {
    try {
      await _api.writeSessionValue(_key, text);
    } catch (_) {/* the photo is simply not found again */}
  }
}
