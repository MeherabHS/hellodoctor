// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Her two poses. All places are in the pixels of the picture she was drawn
/// from; docs/design/onboarding-guide/make_guide.py makes the files, at twice
/// that size.
enum GuidePose {
  /// An open hand beside her, where the cards land.
  palm(
      Size(700, 545),
      Rect.fromLTRB(218, 124, 360, 182),
      Rect.fromLTRB(252, 196, 348, 284),
      Offset(285, 330),
      (292, 372),
      Offset(380, 470)),

  /// Thumb up.
  thumb(
      Size(590, 593),
      Rect.fromLTRB(284, 138, 412, 192),
      Rect.fromLTRB(314, 206, 402, 290),
      Offset(330, 330),
      (296, 376),
      Offset(530, 700));

  const GuidePose(
      this.size, this.eyes, this.mouth, this.neck, this.neckSpan, this.elbow);
  final Size size;

  /// The parts of her face that change.
  final Rect eyes, mouth;

  /// The picture they are on: the eyes lie above each other, the mouths beside
  /// each other below them.
  Size get face => Size(3 * mouth.width, 2 * eyes.height + mouth.height);

  /// Her head turns about [neck]: everything above [neckSpan] fully, below it
  /// not at all.
  final Offset neck;
  final (double, double) neckSpan;

  /// Her hand turns about this.
  final Offset elbow;

  /// Where a card rests on her open hand.
  static const inHand = Offset(604, 372);

  double _head(Offset p) =>
      p.dx > 470 ? 0 : 1 - _ease(neckSpan.$1, neckSpan.$2, p.dy);

  double _hand(Offset p) => switch (this) {
        palm => p.dx < 440 || p.dy < 300
            ? 0
            // Her elbow is behind the hill.
            : _ease(50, 150, (p - const Offset(468, 556)).distance),
        thumb => _ease(478, 512, p.dx) * (1 - _ease(440, 575, p.dy)),
      };

  /// How far the place [p] moves when she nods and moves her hand.
  Offset moved(Offset p, double nod, double hand) =>
      _turned(p, neck, nod) * _head(p) + _turned(p, elbow, hand) * _hand(p);

  static Offset _turned(Offset p, Offset about, double angle) {
    if (angle == 0) return Offset.zero;
    final d = p - about;
    final c = math.cos(angle) - 1, s = math.sin(angle);
    return Offset(d.dx * c - d.dy * s, d.dx * s + d.dy * c);
  }

  static double _ease(double from, double to, double v) {
    final t = ((v - from) / (to - from)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }
}

enum GuideEyes { open, half, shut }

/// Her own smile, and the three her lips take while she speaks.
enum GuideMouth { smile, closed, small, open }

/// How she is at one moment.
typedef GuideLook = ({
  GuidePose pose,
  double nod,
  double hand,
  GuideEyes eyes,
  GuideMouth mouth
});

/// What her lips do for a letter; Swahili and English share these vowels.
GuideMouth mouthFor(String letter) => switch (letter.toLowerCase()) {
      'a' || 'o' => GuideMouth.open,
      'e' || 'i' => GuideMouth.smile,
      'm' || 'b' || 'p' || 'f' || 'v' || '.' || ',' => GuideMouth.closed,
      _ => GuideMouth.small,
    };

/// Her pictures, unpacked once for as long as the onboarding is open. Tells
/// when a pose is there to be drawn.
class GuideArt extends ChangeNotifier {
  GuideArt(this._configuration);
  final ImageConfiguration _configuration;
  final _layers = <GuidePose, (_Texture body, _Texture face)>{};
  var _gone = false;

  /// How many pixels of her picture a phone needs that draws her [height]
  /// pixels tall: the files have two for each place, and unpacked in full they
  /// would take a phone with a small screen three times the memory.
  static double detail(GuidePose pose, double height) =>
      ((height / pose.size.height * 4).ceil() / 4).clamp(1.0, 2.0);

  /// Unpacks [pose] for a phone that draws her at most [height] pixels tall.
  Future<void> load(GuidePose pose, double height) async {
    final sharp = detail(pose, height);
    Future<_Texture> one(String name, Size places) async {
      final ImageProvider file = AssetImage('assets/onboarding/$name.webp');
      // ResizeImage does not pass on that a file cannot be found.
      await file.obtainKey(_configuration);
      final done = Completer<_Texture>();
      final stream = (sharp == 2
              ? file
              : ResizeImage(file,
                  width: (places.width * sharp).round(),
                  height: (places.height * sharp).round()))
          .resolve(_configuration);
      late final ImageStreamListener listener;
      listener = ImageStreamListener((info, _) {
        stream.removeListener(listener);
        done.complete(_Texture(info, places));
      }, onError: (error, stack) {
        stream.removeListener(listener);
        done.completeError(error, stack);
      });
      stream.addListener(listener);
      return done.future;
    }

    final [body, face] = await Future.wait([
      one('guide_${pose.name}', pose.size),
      one('guide_${pose.name}_face', pose.face),
    ], cleanUp: (texture) => texture.dispose());
    if (_gone) {
      body.dispose();
      face.dispose();
      return;
    }
    _layers[pose] = (body, face);
    notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    for (final (body, face) in _layers.values) {
      body.dispose();
      face.dispose();
    }
    super.dispose();
  }
}

class _Texture {
  /// [places] is what the picture shows, in the pixels she was drawn in.
  _Texture(this._info, Size places)
      : _shader = ui.ImageShader(
            _info.image,
            TileMode.clamp,
            TileMode.clamp,
            Matrix4.diagonal3Values(places.width / _info.image.width,
                    places.height / _info.image.height, 1)
                .storage,
            filterQuality: FilterQuality.medium);
  final ImageInfo _info;
  final ui.ImageShader _shader;
  late final paint = Paint()..shader = _shader;

  void dispose() {
    _shader.dispose();
    _info.dispose();
  }
}

/// Draws her in the box it is given, which has the shape of her pose. The
/// picture is laid over a net of points; moving those turns her head and hand
/// without cutting her up.
class GuidePainter extends CustomPainter {
  GuidePainter(this.art, this.look, {Listenable? repaint})
      : super(repaint: Listenable.merge([art, repaint]));
  final GuideArt art;
  final GuideLook Function() look;

  static final _bodies = {
    GuidePose.palm: _Net(
        GuidePose.palm,
        const [0, 150, 300, 430, 455, 480, 505, 530, 555, 580, 610, 650, 700],
        const [0, 292, 312, 332, 352, 372, 400, 430, 460, 490, 515, 545]),
    GuidePose.thumb: _Net(
        GuidePose.thumb,
        const [0, 150, 300, 440, 478, 490, 501, 512, 550, 590],
        const [0, 296, 316, 336, 356, 376, 440, 475, 510, 545, 575, 593]),
  };
  static final _faces = <(GuidePose, Object), _Net>{};

  static _Net _part(GuidePose pose, Enum part) =>
      _faces.putIfAbsent((pose, part), () {
        final eyes = part is GuideEyes;
        final place = eyes ? pose.eyes : pose.mouth;
        final n = part.index - 1;
        return _Net(pose, [place.left + 1, place.center.dx, place.right - 1],
            [place.top + 1, place.center.dy, place.bottom - 1],
            from: place.topLeft -
                (eyes
                    ? Offset(0, n * place.height)
                    : Offset(n * place.width, 2 * pose.eyes.height)));
      });

  @override
  void paint(Canvas canvas, Size size) {
    final s = look();
    final layers = art._layers[s.pose];
    if (layers == null) return;
    final (body, face) = layers;
    canvas
      ..save()
      ..scale(size.width / s.pose.size.width);
    _bodies[s.pose]!.draw(canvas, body, s);
    if (s.eyes != GuideEyes.open) _part(s.pose, s.eyes).draw(canvas, face, s);
    if (s.mouth != GuideMouth.smile) {
      _part(s.pose, s.mouth).draw(canvas, face, s);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(GuidePainter old) => old.art != art;
}

class _Net {
  _Net(this.pose, List<double> xs, List<double> ys, {Offset from = Offset.zero})
      : _rest = [
          for (final y in ys)
            for (final x in xs) Offset(x, y)
        ],
        _indices = Uint16List.fromList([
          for (var r = 0; r + 1 < ys.length; r++)
            for (var c = 0; c + 1 < xs.length; c++) ...[
              r * xs.length + c,
              r * xs.length + c + 1,
              (r + 1) * xs.length + c,
              r * xs.length + c + 1,
              (r + 1) * xs.length + c + 1,
              (r + 1) * xs.length + c,
            ]
        ]) {
    _texture = Float32List(_rest.length * 2);
    for (final (i, p) in _rest.indexed) {
      _texture[2 * i] = p.dx - from.dx;
      _texture[2 * i + 1] = p.dy - from.dy;
    }
  }
  final GuidePose pose;
  final List<Offset> _rest;
  final Uint16List _indices;
  late final Float32List _texture;

  void draw(Canvas canvas, _Texture texture, GuideLook s) {
    final at = Float32List(_rest.length * 2);
    for (final (i, p) in _rest.indexed) {
      final q = p + pose.moved(p, s.nod, s.hand);
      at[2 * i] = q.dx;
      at[2 * i + 1] = q.dy;
    }
    final net = ui.Vertices.raw(ui.VertexMode.triangles, at,
        textureCoordinates: _texture, indices: _indices);
    canvas.drawVertices(net, BlendMode.srcOver, texture.paint);
    net.dispose();
  }
}
