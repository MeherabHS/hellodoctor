// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/network/api_client.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/patient_splash.dart';
import '../../core/widgets/afya_widgets.dart';
import '../../core/widgets/onboarding_language_switch.dart';
import '../../core/widgets/ready_artwork.dart';
import '../../l10n/app_localizations.dart';
import '../patient/modules/patient_modules.dart';
import 'onboarding_guide.dart';
import 'onboarding_parts.dart';
import 'onboarding_plan.dart';
import 'onboarding_scene.dart';

// The flag's prefix lives with the store that keeps it across sign-out.
export '../../core/network/api_client.dart' show onboardingSeenKey;

/// The "seen" flag for the signed-in account: one per patient account on
/// this phone, read from the access token's subject. A token without one
/// falls back to the phone-wide flag.
String onboardingSeenKeyFor(String? accessToken) {
  final parts = accessToken?.split('.') ?? const <String>[];
  if (parts.length == 3) {
    try {
      final payload = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      if (payload is Map) {
        for (final key in const ['sub', 'patient_id', 'user_id']) {
          final id = payload[key]?.toString() ?? '';
          if (id.isNotEmpty) return '$onboardingSeenKey:$id';
        }
      }
    } catch (_) {/* opaque token: phone-wide flag */}
  }
  return onboardingSeenKey;
}

/// Shows [OnboardingPage] right after sign-in (or after creating an
/// account), once per patient account on this phone, then [child] (the
/// signed-in app). Product owner, 2026-11-21: onboarding follows sign-in in
/// both apps. A storage error never blocks the app: it is treated as
/// "already seen".
class OnboardingGate extends StatefulWidget {
  const OnboardingGate({super.key, required this.store, required this.child});
  final TokenStore store;
  final Widget child;
  @override
  State<OnboardingGate> createState() => _OnboardingGateState();
}

class _OnboardingGateState extends State<OnboardingGate> {
  bool? _seen;
  String _key = onboardingSeenKey;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    try {
      _key = onboardingSeenKeyFor(await widget.store.read('access_token'));
      final value = await widget.store.read(_key);
      _set(value != null);
    } catch (_) {
      _set(true);
    }
  }

  void _set(bool seen) {
    if (mounted) setState(() => _seen = seen);
  }

  Future<void> _finish() async {
    _set(true);
    try {
      await widget.store.write(_key, '1');
    } catch (_) {/* shown again next launch at worst */}
  }

  @override
  Widget build(BuildContext context) => switch (_seen) {
        // Only for a moment: the opening screen, which is there already.
        null => const PatientSplash(),
        true => widget.child,
        false => OnboardingPage(onDone: _finish),
      };
}

/// "In your hands" (design 1, chosen by the product owner on 2026-12-26), which
/// is what AfyaMkononi means. The guide says Karibu, holds each Home card in
/// her hand and explains it, whichever card is tapped or one after another
/// with the button, and sends the patient on to Home.
///
/// She blinks, and moves and talks while she explains; in between nothing
/// moves, to spare the battery. With Android's "remove animations", and on
/// weak phones, all of it is still.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.onDone});
  final VoidCallback onDone;
  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage>
    with TickerProviderStateMixin {
  static void _nowhere([int? _]) {}
  static const _nav = PatientShellNav(
      openServices: _nowhere,
      openMessages: _nowhere,
      openProfile: _nowhere,
      select: _nowhere);
  static final _order = [for (final row in homeTileRows) ...row];

  /// The share of a change of pose in which she goes down behind the hill.
  static const _turn = .34;

  var _step = TourStep.welcome;

  /// The screen she comes from; null as she first arrives.
  TourStep? _from;

  /// The card in her hand, and the one on its way back to its place.
  var _card = _order.first;
  String? _returning;
  final _explained = <String>{};

  late final _art = GuideArt(createLocalImageConfiguration(context));
  var _still = false, _started = false, _arrived = false;
  Timer? _arriveAnyway, _nextBlink;
  final _random = math.Random();
  final _scroll = ScrollController();

  late final _move = AnimationController(vsync: this);
  late final _fly = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 760), value: 1);
  late final _say = AnimationController(vsync: this, value: 1);
  late final _blink = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 210), value: 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
      _nextBlink?.cancel();
      for (final c in [if (_arrived) _move, _fly, _say, _blink]) {
        c.value = 1;
      }
    }
    if (_started) return;
    _started = true;
    _move.addStatusListener(_unpackRest);
    unawaited(_unpack());
    // The words and buttons never wait long for her picture.
    _arriveAnyway = Timer(const Duration(milliseconds: 700), _arrive);
  }

  Future<void> _unpackHer(GuidePose pose) async {
    final view = MediaQuery.of(context);
    try {
      await _art.load(pose,
          TourPlan.tallest(pose, view.size.width) * view.devicePixelRatio);
    } catch (_) {/* the tour works without her picture */}
  }

  Future<void> _unpack() async {
    await _unpackHer(GuidePose.palm);
    // What a phone draws for the first time takes it much longer. So she, her
    // bubble and her card are drawn once out of sight, and she only moves when
    // the frames after that are through.
    for (var i = 0; i < 3 && mounted && !_still; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }
    _arrive();
  }

  void _arrive() {
    if (_arrived || !mounted) return;
    setState(() => _arrived = true);
    _arriveAnyway?.cancel();
    _play(_move, 1250);
    _blinkLater();
  }

  /// What the first screen does not need, once nothing moves there: unpacking
  /// it in the meantime would make her stutter.
  Future<void> _unpackRest(AnimationStatus status) async {
    if (status != AnimationStatus.completed || !mounted) return;
    _move.removeStatusListener(_unpackRest);
    // The cards' pictures, for the tour and then for Home.
    await readyArtwork(context, folders: const ['assets/tiles/'], dark: false);
    if (mounted) await _unpackHer(GuidePose.thumb);
  }

  @override
  void dispose() {
    _arriveAnyway?.cancel();
    _nextBlink?.cancel();
    for (final c in [_move, _fly, _say, _blink]) {
      c.dispose();
    }
    _scroll.dispose();
    _art.dispose();
    super.dispose();
  }

  void _play(AnimationController c, [int? milliseconds]) {
    if (milliseconds != null) c.duration = Duration(milliseconds: milliseconds);
    if (_still) {
      c.value = 1;
    } else {
      c.forward(from: 0);
    }
  }

  void _blinkLater() {
    _nextBlink?.cancel();
    if (_still) return;
    _nextBlink =
        Timer(Duration(milliseconds: 2000 + _random.nextInt(2600)), () {
      _play(_blink);
      _blinkLater();
    });
  }

  // --- The tour --------------------------------------------------------------

  void _go(TourStep to) {
    final turns = _poseOf(to) != _poseOf(_step);
    setState(() {
      _from = _step;
      _step = to;
      _returning = null;
      if (to == TourStep.welcome) _card = _order.first;
      if (to == TourStep.tour) _explained.add(_card);
    });
    _arrived = true;
    _fly.value = 1;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (to == TourStep.tour && !_still) {
      // She starts once her bubble is there.
      _say.value = 0;
      _play(_move, turns ? 860 : 680);
      _move.addStatusListener(_speakOnArrival);
    } else {
      _say.value = 1;
      _play(_move, turns ? 860 : 680);
    }
  }

  void _speakOnArrival(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _move.removeStatusListener(_speakOnArrival);
    if (mounted && _step == TourStep.tour && _say.value == 0) _speak();
  }

  /// Puts the card in her hand and explains it; the one she has explains
  /// itself again.
  void _explain(String id) {
    if (id != _card) {
      setState(() {
        _returning = _card;
        _card = id;
        _explained.add(id);
      });
      _play(_fly);
    }
    _speak();
    if (_scroll.hasClients && _scroll.offset > 0) {
      _still
          ? _scroll.jumpTo(0)
          : _scroll.animateTo(0,
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic);
    }
  }

  void _speak() {
    final text = _explanation(AppLocalizations.of(context), _card);
    _play(_say, 350 + 27 * text.length);
  }

  /// The next card she has not explained yet, in Home's order.
  String? get _next {
    final at = _order.indexOf(_card);
    for (var i = 1; i < _order.length; i++) {
      final id = _order[(at + i) % _order.length];
      if (!_explained.contains(id)) return id;
    }
    return null;
  }

  void _onButton() {
    switch (_step) {
      case TourStep.welcome:
        _go(TourStep.tour);
      case TourStep.tour:
        final next = _next;
        next == null ? _go(TourStep.finish) : _explain(next);
      case TourStep.finish:
        widget.onDone();
    }
  }

  static String _explanation(AppLocalizations l, String id) => switch (id) {
        'prevention' => l.onboardingCardPrevention,
        'support_chat' => l.onboardingCardSupportChat,
        'peer' => l.onboardingCardPeer,
        'book' => l.onboardingCardBook,
        'reminders' => l.onboardingCardReminders,
        'records' => l.onboardingCardRecords,
        'facilities' => l.onboardingCardFacilities,
        'videos' => l.onboardingCardVideos,
        _ => l.onboardingCardMore,
      };

  // --- Her movement ----------------------------------------------------------

  static GuidePose _poseOf(TourStep step) =>
      step == TourStep.finish ? GuidePose.thumb : GuidePose.palm;

  /// A share of the time between [from] and [to].
  static double _part(double t, double from, double to) =>
      ((t - from) / (to - from)).clamp(0.0, 1.0);

  /// Arrives a touch too far and settles.
  static double _settle(double t) {
    final x = t - 1;
    return 1 + 1.8 * x * x * x + .8 * x * x;
  }

  late TourPlan _plan, _before;
  late String _spoken;

  bool get _turns => _from != null && _poseOf(_from!) != _poseOf(_step);
  double get _t => Curves.easeInOutCubic.transform(_move.value);

  SceneLook _scene() {
    if (_from != null) return SceneLook.lerp(_before.scene, _plan.scene, _t);
    // The sun comes up as the app is opened.
    final s = _plan.scene;
    final up = Curves.easeOutCubic.transform(_part(_move.value, 0, .75));
    return s.copyWith(
        sun: Offset(s.sun.dx,
            s.land + s.sunSize + (s.sun.dy - s.land - s.sunSize) * up));
  }

  /// Where she is, coming up from behind the hill on arrival and when she
  /// changes her pose.
  Rect _guideBox() {
    final t = _move.value;
    if (_from != null && !_turns) {
      return Rect.lerp(_before.guide, _plan.guide, _t)!;
    }
    if (_turns && t < _turn) {
      final box = _before.guide;
      return box.translate(
          0, box.height * Curves.easeInCubic.transform(t / _turn));
    }
    final box = _plan.guide;
    final up = _turns ? _part(t, _turn, .9) : _part(t, .14, .62);
    return box.translate(0, box.height * (1 - _settle(up)));
  }

  GuideLook _look() {
    final t = _move.value;
    final s = _say.value;
    var nod = 0.0, hand = 0.0;
    var mouth = GuideMouth.smile;
    if (s > 0 && s < 1) {
      final seconds = s * _say.duration!.inMilliseconds / 1000;
      final swell = math.sin(math.pi * s);
      nod = swell *
          (.024 * math.sin(seconds * 3.1) + .012 * math.sin(seconds * 5.3));
      hand = swell * .03 * math.sin(seconds * 2.6);
      mouth = mouthFor(_spoken[(s * (_spoken.length - 1)).floor()]);
    }
    if (_from == null && t > .66 && t < 1) {
      const hello = 'Karibuuu';
      final q = _part(t, .66, 1);
      mouth = mouthFor(hello[(q * (hello.length - 1)).floor()]);
      nod = .03 * math.sin(q * math.pi * 2) * (1 - q);
    }
    // Her hand gives a little under a card that lands on it.
    double give(double q) =>
        .1 * math.sin(q * math.pi * 2) * math.pow(1 - q, 1.4);
    if (_fly.value < 1) hand += give(_part(_fly.value, .56, 1));
    if (_from == null) hand += give(_part(t, .74, 1));
    if (_step == TourStep.finish) {
      final q = _part(t, .62, 1);
      hand = .07 * math.sin(q * math.pi * 3) * (1 - q);
    }
    final b = _blink.value;
    return (
      pose: _turns && t < _turn ? _poseOf(_from!) : _poseOf(_step),
      nod: nod,
      hand: hand,
      eyes: b >= 1
          ? GuideEyes.open
          : b > .28 && b < .7
              ? GuideEyes.shut
              : GuideEyes.half,
      mouth: mouth,
    );
  }

  /// The card on her palm, moving with it.
  Rect _handBox() {
    final guide = _guideBox();
    final h = guide.height;
    final (x0, y0, k0) = (_from == null ? _plan : _before).card;
    final (x1, y1, k1) = _plan.card;
    final t = _t;
    double mix(double a, double b) => a + (b - a) * t;
    final look = _look();
    final moved = look.pose.moved(GuidePose.inHand, look.nod, look.hand) *
        (h / look.pose.size.height);
    final s = _say.value;
    final float = s > 0 && s < 1
        ? -.018 * h * math.sin(math.pi * s) * (1 + math.sin(s * 17)) / 2
        : 0.0;
    final size = mix(k0, k1) * h;
    return Rect.fromLTWH(guide.left + mix(x0, x1) * h + moved.dx,
        guide.top + mix(y0, y1) * h + moved.dy + float, size, size);
  }

  /// How large the card in her hand is while it comes or goes with her.
  double _handScale() {
    final t = _move.value;
    if (_from == null) return _settle(_part(t, .55, .78));
    if (_step == TourStep.finish) return 1 - _part(t, 0, _turn * .8);
    if (_from == TourStep.finish) return _settle(_part(t, .62, 1));
    return 1;
  }

  // --- The page --------------------------------------------------------------

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: _step == TourStep.welcome,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && _step != TourStep.welcome) {
            _go(TourStep.values[_step.index - 1]);
          }
        },
        child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: patientOverlayStyle(onBlack: true),
            child: Scaffold(
                backgroundColor: TourColors.hill,
                body: LayoutBuilder(
                    builder: (context, c) => _page(context, c.biggest)))),
      );

  (Object, TourText)? _measured;

  TourText _measure(
      BuildContext context, double column, Map<String, PatientModule> modules) {
    final l = AppLocalizations.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final key = (column, scaler, l.localeName);
    if (_measured case (final Object k, final text) when k == key) return text;
    final base = DefaultTextStyle.of(context).style;
    Size size(String text, TextStyle style, double width,
        {TextScaler? scale, int? lines}) {
      final p = TextPainter(
          text: TextSpan(text: text, style: base.merge(style)),
          textDirection: Directionality.of(context),
          textScaler: scale ?? scaler,
          maxLines: lines)
        ..layout(maxWidth: width);
      final result = p.size;
      p.dispose();
      return result;
    }

    double tallest(Iterable<double> heights) => heights.reduce(math.max);
    final large = TourType.large(context);
    final wide = column - 2 * TourPlan.wordsSide;
    double words(String title, String body) =>
        size(title, TourType.title(column), wide, scale: large).height +
        12 +
        size(body, TourType.body, wide).height;
    final speech = column - 2 * TourPlan.side - _speechPadding.horizontal;
    // Every name in the same letters, small enough for the longest to stay on
    // one line where that can be read.
    final longest = [
      for (final id in _order)
        size(oneLine(modules[id]!.label), TourType.speechTitle, double.infinity)
            .width
    ].reduce(math.max);
    final name = (TourType.speechTitle.fontSize! * (speech - 1) / longest)
        .clamp(14.5, TourType.speechTitle.fontSize!);
    final hello = size(l.onboardingKaribu, TourType.hello, wide, scale: large);
    final text = TourText(
        hello: Size(
            math.min(hello.width.ceilToDouble() + _helloPadding.horizontal,
                column - 24),
            hello.height.ceilToDouble() + _helloPadding.vertical),
        name: name,
        speech: tallest([
              for (final id in _order)
                size(
                            oneLine(modules[id]!.label),
                            TourType.speechTitle.copyWith(fontSize: name),
                            speech)
                        .height +
                    3 +
                    size(_explanation(l, id), TourType.speech, speech).height
            ]).ceilToDouble() +
            _speechPadding.vertical,
        tileLabel: tallest([
          for (final id in _order)
            if (homeTileLook(id) != AfyaTileLook.small)
              TourTile.wideLabel(
                  column,
                  (style, width) =>
                      size(oneLine(modules[id]!.label), style, width).height)
            else
              size(oneLine(modules[id]!.label), TourType.tile,
                      TourTile.textWidth(TourPlan.thirdOf(column)),
                      lines: TourTile.lines(context, TourPlan.thirdOf(column)))
                  .height
        ]).ceilToDouble(),
        welcome: words(l.onboardingWelcomeTitle, l.onboardingWelcomeBody)
            .ceilToDouble(),
        finish:
            words(l.onboardingReadyTitle, l.onboardingReadyBody).ceilToDouble(),
        button: math.max(56, scaler.scale(17) * 2.4 + 14));
    _measured = (key, text);
    return text;
  }

  static const _speechPadding = EdgeInsets.fromLTRB(18, 13, 18, 15);
  static const _helloPadding = EdgeInsets.fromLTRB(26, 12, 26, 14);

  Widget _page(BuildContext context, Size view) {
    final l = AppLocalizations.of(context);
    final modules = {for (final m in patientModules(context, _nav)) m.id: m};
    final inset = MediaQuery.paddingOf(context);
    final text = _measure(context, TourPlan.columnOf(view.width), modules);
    _plan = TourPlan.of(_step, view, inset, text);
    _before = _from == null ? _plan : TourPlan.of(_from!, view, inset, text);
    _spoken = _explanation(l, _card);
    final bar = TourPlan.barHeight(text, inset);
    final next = _next;
    return Stack(children: [
      Positioned.fill(
        child: SingleChildScrollView(
          controller: _scroll,
          physics: const ClampingScrollPhysics(),
          child: SizedBox(
            width: view.width,
            height: _plan.height,
            child: Stack(clipBehavior: Clip.hardEdge, children: [
              Positioned.fill(
                  child: _picture(SavannaPainter(_scene, repaint: _move))),
              AnimatedBuilder(
                  animation: _move,
                  child: _picture(GuidePainter(_art, _look,
                      repaint: Listenable.merge([_move, _say, _fly, _blink]))),
                  builder: (_, child) => Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: _scene().hill + belowHill,
                      child: ClipRect(
                          child: Stack(clipBehavior: Clip.none, children: [
                        Positioned.fromRect(rect: _guideBox(), child: child!)
                      ])))),
              Positioned.fill(
                  child: _picture(FrontHillPainter(_scene, repaint: _move))),
              if (_from != null) _onHill(_from!, _before, l, modules),
              _onHill(_step, _plan, l, modules),
              if (_from != null) _bubble(_from!, _before, text, l, modules),
              _bubble(_step, _plan, text, l, modules),
              if (_returning case final id?)
                _flyingCard(modules[id]!, returning: true),
              _flyingCard(modules[_card]!),
              Positioned(
                  top: inset.top + TourPlan.controlsTop,
                  right: _plan.left + TourPlan.side,
                  height: TourPlan.controls,
                  child: Row(children: [
                    SizedBox(
                        width: TourType.large(context).scale(86),
                        child: MediaQuery.withClampedTextScaling(
                            maxScaleFactor: 1.4,
                            child: const OnboardingLanguageSwitch(
                                fill: TourColors.pill,
                                active: TourColors.gold,
                                text: Colors.white,
                                activeText: TourColors.ink,
                                fontSize: 14))),
                    const SizedBox(width: 10),
                    SkipPill(
                        key: const ValueKey('onboarding-skip'),
                        onTap: widget.onDone),
                  ])),
            ]),
          ),
        ),
      ),
      if (!_arrived && !_still)
        Positioned(
            // Under the button.
            left: _plan.left + 60,
            right: _plan.left + 60,
            bottom: bar - TourPlan.barTop - text.button + 14,
            height: text.button - 28,
            child: ExcludeSemantics(
                child: FittedBox(
                    child: Row(children: [
              CustomPaint(
                  painter: GuidePainter(_art, _look),
                  size: GuidePose.palm.size),
              HandCard(module: modules[_card]!, white: true),
              const SizedBox(width: 30),
              SpeechBubble(
                  tail: 40,
                  padding: _helloPadding,
                  child: Text(l.onboardingKaribu, style: TourType.hello)),
            ])))),
      Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: bar,
          child: DecoratedBox(
              // Cards that scroll go under it with a soft edge.
              decoration: BoxDecoration(
                  gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0, TourPlan.barTop / bar],
                      colors: const [Color(0x000B4F34), TourColors.hill])),
              child: Padding(
                  padding: EdgeInsets.fromLTRB(
                      _plan.left + TourPlan.side,
                      TourPlan.barTop,
                      _plan.left + TourPlan.side,
                      bar - TourPlan.barTop - text.button),
                  child: TourButton(
                      key: const ValueKey('onboarding-next'),
                      label: switch (_step) {
                        TourStep.welcome => l.onboardingShowMe,
                        TourStep.tour => next == null
                            ? l.onboardingFinishTour
                            : l.onboardingNextCard(
                                oneLine(modules[next]!.label)),
                        TourStep.finish => l.onboardingGetStarted,
                      },
                      arrow: _step != TourStep.finish,
                      onTap: _onButton)))),
    ]);
  }

  static Widget _picture(CustomPainter painter) => IgnorePointer(
      child: RepaintBoundary(
          child: CustomPaint(painter: painter, size: Size.infinite)));

  /// The words or cards of [step] on the hill. The old ones sink out of the
  /// screen, the new ones come up from there.
  Widget _onHill(TourStep step, TourPlan plan, AppLocalizations l,
      Map<String, PatientModule> modules) {
    final leaving = step != _step;
    final Widget child;
    if (step == TourStep.tour) {
      child = Stack(clipBehavior: Clip.none, children: [
        for (final id in _order)
          Positioned.fromRect(
              rect: plan.tiles[id]!.translate(0, -plan.words),
              child: TourTile(
                  key: ValueKey('onboarding-card-$id'),
                  module: modules[id]!,
                  size: plan.tiles[id]!.size,
                  picture: plan.picture,
                  chosen: id == _card,
                  explained: _explained.contains(id),
                  onTap: () => _explain(id))),
      ]);
    } else {
      final welcome = step == TourStep.welcome;
      child = Padding(
          padding:
              EdgeInsets.symmetric(horizontal: plan.left + TourPlan.wordsSide),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Semantics(
                header: true,
                child: Text(
                    welcome ? l.onboardingWelcomeTitle : l.onboardingReadyTitle,
                    textScaler: TourType.large(context),
                    style: TourType.title(plan.width))),
            const SizedBox(height: 12),
            Text(welcome ? l.onboardingWelcomeBody : l.onboardingReadyBody,
                style: TourType.body),
          ]));
    }
    return AnimatedBuilder(
        key: ValueKey(('on hill', step)),
        animation: _move,
        child: ExcludeSemantics(
            excluding: leaving,
            child: IgnorePointer(
                ignoring: leaving, child: RepaintBoundary(child: child))),
        builder: (_, child) {
          final t = _move.value;
          final down = leaving
              ? Curves.easeInCubic.transform(_part(t, 0, .42))
              : 1 -
                  Curves.easeOutCubic
                      .transform(_part(t, _from == null ? .2 : .36, 1));
          if (leaving && down >= 1) return const SizedBox.shrink();
          return Positioned(
              left: 0,
              right: 0,
              top: plan.words + down * (plan.height - plan.words),
              height: plan.height - plan.words,
              child: child!);
        });
  }

  /// Her bubble grows or shrinks to the words of the next card.
  Widget _growing({required Widget child}) => _still
      ? child
      : AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topLeft,
          child: child);

  Widget _bubble(TourStep step, TourPlan plan, TourText text,
      AppLocalizations l, Map<String, PatientModule> modules) {
    if (step == TourStep.finish) return const SizedBox.shrink();
    final leaving = step != _step;
    final welcome = step == TourStep.welcome;
    final double left, width, height;
    if (welcome) {
      width = text.hello.width;
      height = text.hello.height;
      left = (plan.guide.left + .557 * plan.guide.height)
          .clamp(plan.left + 12, plan.left + plan.width - 12 - width);
    } else {
      width = plan.width - 2 * TourPlan.side;
      height = text.speech;
      left = plan.left + TourPlan.side;
    }
    final tail = (plan.speechTail - left).clamp(28.0, width - 48);
    final name = oneLine(modules[_card]!.label);
    final child = welcome
        ? SpeechBubble(
            tail: tail,
            padding: _helloPadding,
            child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(l.onboardingKaribu,
                    maxLines: 1,
                    textScaler: TourType.large(context),
                    style: TourType.hello)))
        : Align(
            alignment: Alignment.bottomCenter,
            // One name and explanation, read aloud as she turns to a card.
            child: Semantics(
                container: true,
                liveRegion: true,
                label: '$name. $_spoken',
                excludeSemantics: true,
                child: SpeechBubble(
                    tail: tail,
                    padding: _speechPadding,
                    child: _growing(
                        child: SizedBox(
                            width: width - _speechPadding.horizontal,
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(name,
                                      style: TourType.speechTitle
                                          .copyWith(fontSize: text.name)),
                                  const SizedBox(height: 3),
                                  SpokenText(_spoken,
                                      spoken: _say, style: TourType.speech),
                                ]))))));
    return Positioned(
        key: ValueKey(('bubble', step)),
        left: left,
        top: plan.speechBottom - height,
        width: width,
        height: height,
        child: AnimatedBuilder(
            animation: _move,
            child: ExcludeSemantics(
                excluding: leaving, child: RepaintBoundary(child: child)),
            builder: (_, child) {
              final t = _move.value;
              final scale = leaving
                  ? 1 - _part(t, 0, .24)
                  : _settle(_part(
                      t, _from == null ? .62 : .5, _from == null ? .84 : .92));
              return scale <= 0
                  ? const SizedBox.shrink()
                  // It grows out of her mouth.
                  : Transform.scale(
                      scale: scale,
                      origin: Offset(tail - width / 2, height / 2 + 14),
                      child: child);
            }));
  }

  /// The card in her hand, or on its way there from its place on the hill;
  /// [returning], the one before it on its way back.
  Widget _flyingCard(PatientModule module, {bool returning = false}) {
    const size = HandCard.size;
    return Positioned(
        key: ValueKey(('card', module.id)),
        left: 0,
        top: 0,
        child: IgnorePointer(
            child: ExcludeSemantics(
                child: AnimatedBuilder(
                    animation: Listenable.merge([_move, _fly, _say]),
                    child: RepaintBoundary(
                        child: HandCard(
                            module: module,
                            white: _step == TourStep.welcome,
                            turn: Duration(milliseconds: _still ? 0 : 420))),
                    builder: (_, child) {
                      final hand = _handBox();
                      var center = hand.center;
                      var scale = hand.width / size * _handScale();
                      var turn = 0.0;
                      final v = _fly.value;
                      final tile = _plan.tiles[module.id];
                      if (v < 1 && tile != null) {
                        final from =
                            TourTile.pictureOn(tile, module.id, _plan.picture);
                        final p = Curves.easeInOutCubic
                            .transform(_part(v, 0, returning ? .5 : .6));
                        final t = returning ? 1 - p : p;
                        final a = from.center, b = hand.center;
                        // Along the hill and up into her hand, never across
                        // her face.
                        final corner = Offset(
                            b.dx + hand.width * (returning ? .45 : .2),
                            a.dy + (b.dy - a.dy) * (returning ? .6 : .3));
                        center = a * ((1 - t) * (1 - t)) +
                            corner * (2 * t * (1 - t)) +
                            b * (t * t);
                        final small = from.width * 1.1 / size;
                        scale = small + (scale - small) * t;
                        turn = .22 *
                            math.sin(math.pi * t) *
                            (a.dx < b.dx ? 1 : -1);
                      }
                      if (scale <= .01 ||
                          (returning && v >= .5) ||
                          (_step == TourStep.finish && _move.value >= _turn)) {
                        return const SizedBox.shrink();
                      }
                      return Transform(
                          transform: Matrix4.identity()
                            ..translateByDouble(center.dx - size / 2,
                                center.dy - size / 2, 0, 1)
                            ..translateByDouble(size / 2, size / 2, 0, 1)
                            ..rotateZ(turn)
                            ..scaleByDouble(scale, scale, 1, 1)
                            ..translateByDouble(-size / 2, -size / 2, 0, 1),
                          child: child);
                    }))));
  }
}
