// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/notifications/unread_chats.dart';
import '../../../core/theme/patient_glass.dart';
import '../../../core/widgets/empty_art.dart';
import '../../../core/widgets/glass.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/tokens.dart';
import '../../../core/widgets/afya_bottom_nav.dart';
import '../../../core/widgets/afya_widgets.dart';
import '../home/brand_header.dart';
import 'patient_modules.dart';

/// Frame shared by the module screens (reference panels 2-8 and 11): a
/// back-arrow title bar, the body, and the bottom navigation with Services
/// active. Tapping a tab returns to the shell and selects it.
class AfyaModuleScaffold extends StatelessWidget {
  const AfyaModuleScaffold(
      {super.key,
      required this.title,
      required this.nav,
      required this.builder,
      this.selectedTab = 1,
      this.appHeader});
  final String title;
  final PatientShellNav nav;

  /// The page, built inside the frame. Its context knows how high the bottom
  /// bar is; the context outside the frame does not, and pages that asked
  /// there kept their last controls hidden under the bar (2026-12-25).
  final WidgetBuilder builder;
  final int selectedTab;

  /// When set, the app's main header (logo, bell, avatar) sits above the
  /// back-arrow title, as on the HIV Prevention & Sexual Health screens.
  final AppHeaderDeps? appHeader;
  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: PatientTokens.bg,
        // The glass nav bar shows the page scrolling under it.
        extendBody: true,
        body: SafeArea(
            bottom: false,
            child: Column(children: [
              if (appHeader != null) AfyaBrandHeader(deps: appHeader!),
              AfyaBackHeader(title.replaceAll('\n', ' ')),
              Expanded(child: Builder(builder: builder)),
            ])),
        bottomNavigationBar: SafeArea(
            top: false,
            child: UnreadChatsBuilder(
                builder: (_, unread) => PatientBottomNav(
                    selected: selectedTab,
                    unread: unread?.total ?? 0,
                    onSelected: (i) {
                      Navigator.of(context).popUntil((r) => r.isFirst);
                      nav.select(i);
                    }))),
      );
}

/// [base] plus the room the glass bottom bar takes. Module screens scroll
/// under the bar (the scaffold's `extendBody` adds its height to the body's
/// bottom padding); a list with its own fixed padding must add it too, or its
/// last controls stay hidden under the bar (bug audit F1). [context] is the one
/// [AfyaModuleScaffold.builder] gives.
EdgeInsets clearBottomBar(BuildContext context, EdgeInsets base) =>
    base.copyWith(bottom: base.bottom + MediaQuery.paddingOf(context).bottom);

/// Pill tabs. Equal-width switches (Active / Past) are one glass capsule
/// like the bottom bar, the chosen side a green-tinted glass (premium layer
/// M2, 2026-12-22). Content-width pills keep the solid green active pill on
/// glass neighbours.
class AfyaSegmentedTabs extends StatelessWidget {
  const AfyaSegmentedTabs(
      {super.key,
      required this.labels,
      required this.selected,
      required this.onSelected,
      this.expand = false});
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  /// Equal-width tabs filling the row (panels 5 and 6) instead of
  /// content-width pills (panel 2).
  final bool expand;
  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (expand) {
      final n = labels.length;
      return Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
            color: g.nav,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: g.navLine)),
        child: Stack(children: [
          // One pill that slides to the chosen side.
          Positioned.fill(
            child: AnimatedAlign(
              duration: Duration(milliseconds: still ? 0 : 240),
              curve: Curves.easeOutCubic,
              alignment: Alignment(n < 2 ? 0 : -1 + 2 * selected / (n - 1), 0),
              child: FractionallySizedBox(
                widthFactor: 1 / n,
                heightFactor: 1,
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: g.selected,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: g.selectedLine))),
              ),
            ),
          ),
          Row(children: [
            for (var i = 0; i < n; i++)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: i == selected,
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: () => onSelected(i),
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(labels[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: i == selected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: i == selected
                                    ? g.selectedText
                                    : g.navText)),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ]),
      );
    }

    Widget tab(int i) {
      final on = i == selected;
      return Semantics(
          button: true,
          selected: on,
          child: AnimatedContainer(
            duration: Duration(milliseconds: still ? 0 : 200),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
                color: on ? PatientTokens.primary : g.card,
                borderRadius: BorderRadius.circular(12),
                border: on ? null : Border.all(color: g.cardLine)),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                onTap: () => onSelected(i),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  constraints:
                      const BoxConstraints(minHeight: 48, minWidth: 64),
                  alignment: Alignment.center,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Text(labels[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: on ? FontWeight.w700 : FontWeight.w600,
                          color: on ? Colors.white : PatientTokens.ink)),
                ),
              ),
            ),
          ));
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          tab(i),
        ]
      ]),
    );
  }
}

/// Soft white card with shadow, the reference's standard row container.
class AfyaCard extends StatelessWidget {
  const AfyaCard(
      {super.key,
      required this.child,
      this.onTap,
      this.color = PatientTokens.surface,
      this.shadow = true,
      this.padding = const EdgeInsets.all(12)});
  final Widget child;
  final VoidCallback? onTap;
  final Color color;
  final bool shadow;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) => GlassCard(
        // White cards become clear glass; coloured ones keep their colour as
        // tinted glass.
        tint:
            color == PatientTokens.surface ? null : color.withValues(alpha: .7),
        padding: padding,
        onTap: onTap,
        child: child,
      );
}

/// Tinted information card: leading icon, coloured title, body lines.
class AfyaInfoCard extends StatelessWidget {
  const AfyaInfoCard(
      {super.key,
      required this.icon,
      required this.title,
      required this.body,
      this.background = PatientTokens.infoCard,
      this.accent = PatientTokens.infoAccent});
  final IconData icon;
  final String title, body;
  final Color background, accent;
  @override
  Widget build(BuildContext context) => GlassCard(
        // Tinted glass, the icon on a small badge (the lock on privacy
        // notes).
        tint: background.withValues(alpha: .72),
        padding: const EdgeInsets.fromLTRB(14, 14, 16, 16),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: .7),
                border: Border.all(color: accent.withValues(alpha: .25))),
            child: Icon(icon, color: accent, size: 21),
          ),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: accent)),
                const SizedBox(height: 6),
                Text(body,
                    style: const TextStyle(
                        fontSize: 12.5, height: 1.6, color: PatientTokens.ink)),
              ])),
        ]),
      );
}

/// Full-width pill call-to-action with a leading icon. A null [onPressed]
/// renders it disabled, used where the feature behind it does not exist yet.
class AfyaPillButton extends StatelessWidget {
  const AfyaPillButton(
      {super.key,
      required this.label,
      this.icon,
      this.picture,
      required this.onPressed,
      this.color = PatientTokens.primary})
      : assert((icon == null) != (picture == null));
  final String label;
  final IconData? icon;

  /// One of the app's own 3D pictures ([AfyaTileArt]) in place of [icon].
  final String? picture;
  final VoidCallback? onPressed;
  final Color color;
  @override
  Widget build(BuildContext context) => Pressable(
      enabled: onPressed != null,
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: onPressed,
          icon: picture == null
              ? Icon(icon, size: 20)
              : AfyaTileArt(picture!, size: 34),
          label: Text(label, textAlign: TextAlign.center),
          style: FilledButton.styleFrom(
              backgroundColor: color,
              foregroundColor: Colors.white,
              disabledBackgroundColor: color.withValues(alpha: .35),
              disabledForegroundColor: Colors.white,
              minimumSize: const Size.fromHeight(52),
              shape: const StadiumBorder(),
              textStyle: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 15,
                  fontWeight: FontWeight.w700)),
        ),
      ));
}

/// Green check and a line of text (panels 8 and 11).
class AfyaCheckRow extends StatelessWidget {
  const AfyaCheckRow(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.check_circle_rounded,
              color: PatientTokens.primary, size: 22),
          const SizedBox(width: 14),
          Expanded(
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 14, height: 1.4, color: PatientTokens.ink))),
        ]),
      );
}

/// Centred note for a tab or section whose feature has no backend yet.
class AfyaUnavailableNote extends StatelessWidget {
  const AfyaUnavailableNote(
      {super.key,
      required this.icon,
      this.title,
      required this.body,
      this.character});
  final IconData icon;
  final String? title;
  final String body;

  /// One of [AfyaCharacter]: draws the empty-state picture (premium layer
  /// R2) instead of the plain icon.
  final String? character;
  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.symmetric(
            horizontal: 12, vertical: character == null ? 36 : 20),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (character != null)
            EmptyArt(character: character!, icon: icon)
          else
            AfyaIconTile(
                icon: icon,
                color: PatientTokens.navInactive,
                background: PatientTokens.surfaceSubtle,
                size: 64),
          if (title != null) ...[
            const SizedBox(height: 16),
            Text(title!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: PatientTokens.text)),
          ],
          const SizedBox(height: 8),
          Text(body,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 13.5, height: 1.5, color: PatientTokens.textSub)),
        ]),
      );
}

/// Support-chat category tile (reference panel 3): a rounded gradient square
/// with a white glyph, drawn natively so it is sharp at any density.
class AfyaGradientIcon extends StatelessWidget {
  const AfyaGradientIcon(
      {super.key,
      required this.colors,
      this.icon,
      this.ribbon = false,
      this.size = 56});
  final List<Color> colors;
  final IconData? icon;

  /// Draws an awareness ribbon instead of [icon] (no Material glyph exists).
  final bool ribbon;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(size * .26),
            gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: colors)),
        child: ribbon
            ? CustomPaint(
                size: Size.square(size * .56), painter: _RibbonPainter())
            : Icon(icon, color: Colors.white, size: size * .56),
      );
}

class _RibbonPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s.width * .17
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final w = s.width, h = s.height;
    final path = Path()
      ..moveTo(w * .22, h * .96)
      ..lineTo(w * .68, h * .30)
      ..cubicTo(w * .78, h * .12, w * .62, h * .04, w * .5, h * .04)
      ..cubicTo(w * .38, h * .04, w * .22, h * .12, w * .32, h * .30)
      ..lineTo(w * .78, h * .96);
    canvas.drawPath(path, p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Hero card for a character illustration (panels 4 and 8): a tinted rounded
/// card with the transparent character standing on its bottom edge. [panel]
/// adds the paler inner rectangle the doctor panel shows behind the figure.
class AfyaCharacterCard extends StatelessWidget {
  const AfyaCharacterCard(this.name,
      {super.key, required this.background, this.panel, this.height = 172});
  final String name;
  final Color background;
  final Color? panel;
  final double height;
  // Premium layer B1 (2026-12-22): a tinted glass card, a faint glow
  // behind the character.
  @override
  Widget build(BuildContext context) => GlassCard(
        tint: background.withValues(alpha: .72),
        padding: EdgeInsets.zero,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
          child: SizedBox(
            height: height,
            child: Stack(alignment: Alignment.bottomCenter, children: [
              const Positioned.fill(
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        gradient: RadialGradient(
                            center: Alignment(0, .15),
                            radius: .75,
                            colors: [Color(0xCCFFFFFF), Color(0x00FFFFFF)]))),
              ),
              if (panel != null)
                Positioned(
                    top: 14,
                    bottom: 0,
                    child: Container(
                        width: height * .92,
                        decoration: BoxDecoration(
                            color: panel!.withValues(alpha: .75),
                            borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(14))))),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Image.asset('assets/illustrations/$name.webp',
                    fit: BoxFit.contain,
                    alignment: Alignment.bottomCenter,
                    filterQuality: FilterQuality.medium,
                    excludeFromSemantics: true),
              ),
            ]),
          ),
        ),
      );
}

/// Illustration asset clipped to a rounded card, clipped to a rounded
/// card. Decorative: excluded from semantics.
class AfyaArt extends StatelessWidget {
  const AfyaArt(this.name,
      {super.key,
      this.width,
      this.height,
      this.radius = 12,
      this.fit = BoxFit.cover,
      this.alignment = Alignment.center});
  final String name;
  final double? width, height;
  final double radius;
  final BoxFit fit;
  final Alignment alignment;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.asset('assets/illustrations/$name.webp',
            width: width ?? (fit == BoxFit.fitWidth ? double.infinity : null),
            height: height,
            fit: fit,
            alignment: alignment,
            filterQuality: FilterQuality.medium,
            excludeFromSemantics: true),
      );
}
