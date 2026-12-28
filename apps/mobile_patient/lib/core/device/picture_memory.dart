// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// How much memory opened pictures may keep. Flutter's own limit is 100 MB on
/// every phone; when a phone runs out, Android closes the app, and a call with
/// it. Pictures that are on screen always stay.
abstract final class PictureMemory {
  static const _mb = 1024 * 1024;
  static const usual = 48 * _mb, weakPhone = 24 * _mb, inCall = 32 * _mb;
  static int _limit = usual;

  static ImageCache get _pictures => PaintingBinding.instance.imageCache;

  /// Set once at start-up.
  static void limit({required bool weak}) =>
      _pictures.maximumSizeBytes = _limit = weak ? weakPhone : usual;

  /// Video needs the room: what other pages left behind goes.
  static void startCall() => _pictures
    ..clear()
    ..maximumSizeBytes = _limit < inCall ? _limit : inCall;

  static void endCall() => _pictures.maximumSizeBytes = _limit;
}

/// A photo opened at about the size it is shown. A profile photo can be 2,000
/// pixels wide: opened whole, that is 16 MB for a circle the size of a
/// fingertip.
class SmallPhoto extends MemoryImage {
  /// [size] is the longest side it is shown at. Twice that is kept, so a long
  /// photo cut to a circle stays sharp.
  SmallPhoto(super.bytes, {required double size, required double density})
      : longest = (size * density * 2).ceil();

  final int longest;

  @override
  ImageStreamCompleter loadImage(
          MemoryImage key, ImageDecoderCallback decode) =>
      super.loadImage(
          key,
          (buffer, {getTargetSize}) =>
              decode(buffer, getTargetSize: (width, height) {
                if (width <= longest && height <= longest) {
                  return ui.TargetImageSize(width: width, height: height);
                }
                return width >= height
                    ? ui.TargetImageSize(width: longest)
                    : ui.TargetImageSize(height: longest);
              }));

  @override
  bool operator ==(Object other) =>
      super == other && other is SmallPhoto && other.longest == longest;

  @override
  int get hashCode => Object.hash(super.hashCode, longest);
}
