// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/widgets/appear.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import '../../../core/l10n/kenya_time.dart';
import '../../../core/notifications/battery_optimization.dart';
import '../../../core/notifications/local_notification_service.dart';
import '../../../core/network/connectivity_service.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/afya_widgets.dart';
import '../../../core/widgets/empty_art.dart';
import '../../../core/widgets/glass.dart';
import '../../../core/widgets/kenyan_ring.dart';
import '../../../core/theme/patient_glass.dart';
import '../reminders/reminder_models.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/network/screen_refresh.dart';
import '../directory/directory_repository.dart';
import '../directory/doctor_photo_avatar.dart';
import '../modules/afya_module_widgets.dart';
import '../modules/patient_modules.dart';
import '../profile/family_profiles_cubit.dart';
import '../profile/profile_cubit.dart';
import 'brand_header.dart';
import 'home_cubit.dart';
import 'home_tips.dart';
import 'home_models.dart';
import 'upcoming_consultation_section.dart';

/// Home dashboard, rebuilt to reference panel 1 of
/// `docs/design/afyamkononi-patient-ui-reference.jpeg`: brand header, greeting
/// card, hero banner and the 3 x 3 grid of the nine modules. The grid's rows
/// share the height left on screen, so everything is visible without
/// scrolling on ordinary phones; only a screen too small for legible cards
/// (or very large system text) scrolls.
///
/// Differences from the panel, each by product-owner decision:
/// - Card 3 reads "Book Consultation" (v2.1 brief, M03).
/// - No search field (removed 2026-11-17): it only opened the Services
///   directory, which the bottom navigation already does.
///
/// The Emergency Contact banner and the family-profile switcher are not on
/// Home. The Upcoming Consultation card appears only inside the server's
/// consultation window, from 15 minutes before the start (CLAUDE.md rule
/// 2.4); it is re-evaluated every 30 seconds, and the appointment list is
/// reloaded every minute, on resume, on reconnect and when Home is shown
/// again (e.g. after booking).
class PatientHomePage extends StatefulWidget {
  const PatientHomePage({super.key, required this.nav});
  final PatientShellNav nav;

  @override
  State<PatientHomePage> createState() => _PatientHomePageState();
}

class _PatientHomePageState extends State<PatientHomePage> {
  StreamSubscription<NetworkStatus>? _network;
  ScreenRefresh? _appointmentsRefresh;
  Timer? _windowTick;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _appointmentsRefresh ??= ScreenRefresh(
        () => context.read<HomeCubit>().load(),
        interval: const Duration(minutes: 1),
        hasError: () => context.read<HomeCubit>().state.error != null);
    _appointmentsRefresh!.attach(context);
  }

  @override
  void dispose() {
    _network?.cancel();
    _appointmentsRefresh?.dispose();
    _windowTick?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _network =
        context.read<HomeCubit>().repo.connectivity?.changes.listen((status) {
      if (!mounted) return;
      setState(() {});
      if (status == NetworkStatus.online) unawaited(_reload());
    });
    // Re-evaluates the card against the server window without a request, so
    // it appears at T-15 and its "Starts in" badge stays current.
    _windowTick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context
          .read<HomeCubit>()
          .setReminderUser(context.read<ProfileCubit>().state.profile?.userId);
      context.read<HomeCubit>().load();
      context.read<ProfileCubit>().load();
      context.read<FamilyProfilesCubit>().load();
      // Notification permission, then the battery exemption, each after a
      // short explanation (2026-11-20); re-asked on a later launch.
      unawaited(BatteryOptimization.ensureReady(context,
          requestPermission: LocalNotificationService.requestPermission));
    });
  }

  /// The one "Your next step" card (H4, product owner 2026-12-22). First
  /// match wins: a consultation inside its join window (from 15 minutes
  /// before, decided 2026-11-13), a reminder that rings later today, then
  /// one friendly suggestion per visit ([HomeTip], 2026-12-24).
  Widget? _nextStep(HomeState home, bool offline) {
    final appointment = offline ? null : home.homeCardAppointment();
    if (appointment != null) {
      return _UpcomingCard(
          appointment: appointment,
          onOpen: () => openWaitingRoomFor(context, appointment));
    }
    final reminder = home.todayReminder;
    final at = home.todayReminderAt;
    if (reminder != null && at != null) {
      return _ReminderStep(
          reminder: reminder,
          at: at,
          onOpen: () => openModule(context, widget.nav, 'reminders'));
    }
    final tip = offline ? null : home.tip;
    if (tip != null) {
      final cubit = context.read<HomeCubit>();
      return _TipCard(
          tip: tip,
          name:
              _firstName(context.read<ProfileCubit>().state.profile?.fullName),
          onShown: cubit.tipShown,
          onClose: cubit.tipDone,
          onOpen: () {
            cubit.tipDone();
            if (tip.kind == HomeTipKind.learn) {
              openEducation(context, widget.nav);
            } else {
              openModule(context, widget.nav, 'book');
            }
          });
    }
    return null;
  }

  Future<void> _reload() async {
    await Future.wait([
      context.read<HomeCubit>().load(),
      context.read<ProfileCubit>().load(),
      context.read<FamilyProfilesCubit>().load(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      body: SafeArea(
        // The page slides behind the bar; its own end leaves the bar's room.
        bottom: false,
        // Keeps `HomeCubit`'s active profile in sync with the Family
        // Profiles switcher: switching re-queries Upcoming Consultation for
        // the newly active profile.
        child: MultiBlocListener(
          listeners: [
            BlocListener<FamilyProfilesCubit, FamilyProfilesState>(
                listenWhen: (previous, current) =>
                    previous.activeProfileId != current.activeProfileId,
                listener: (context, state) => context
                    .read<HomeCubit>()
                    .setActiveProfile(state.activeProfileId)),
            // Reminders are stored per account.
            BlocListener<ProfileCubit, ProfileState>(
                listenWhen: (previous, current) =>
                    previous.profile?.userId != current.profile?.userId,
                listener: (context, state) => context
                    .read<HomeCubit>()
                    .setReminderUser(state.profile?.userId)),
          ],
          child: RefreshIndicator(
            onRefresh: _reload,
            child: BlocBuilder<ProfileCubit, ProfileState>(
              builder: (context, profileState) {
                return BlocBuilder<HomeCubit, HomeState>(
                  builder: (context, homeState) {
                    final name = profileState.profile?.fullName;
                    // Offline as soon as the device reports no connection,
                    // not only after a request has failed.
                    final offline = homeState.offline ||
                        (context
                                .read<HomeCubit>()
                                .repo
                                .connectivity
                                ?.isOffline ??
                            false);
                    Widget box(Widget child) =>
                        SliverToBoxAdapter(child: child);
                    return CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        box(AfyaBrandHeader(
                            deps: AppHeaderDeps.of(context, widget.nav))),
                        box(_GreetingCard(name: name)),
                        if (_nextStep(homeState, offline) case final step?)
                          box(step),
                        if (offline)
                          box(_OfflineBanner(onRetry: _reload))
                        else
                          box(_HeroBanner(
                              onExplore: () =>
                                  openEducation(context, widget.nav))),
                        // The grid takes exactly the height left on screen,
                        // measured from the viewport and the slivers above,
                        // never the scroll position, so it cannot change
                        // while scrolling.
                        SliverLayoutBuilder(
                            builder: (context, sc) => box(_ServiceGrid(
                                nav: widget.nav,
                                offline: offline,
                                available: offline
                                    ? null
                                    : sc.viewportMainAxisExtent -
                                        sc.precedingScrollExtent -
                                        MediaQuery.paddingOf(context).bottom))),
                        if (offline)
                          box(Padding(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
                            child: AfyaInfoCard(
                                icon: Icons.info_outline_rounded,
                                title: AppLocalizations.of(context)
                                    .offlineLimitedTitle,
                                body: AppLocalizations.of(context)
                                    .offlineLimitedBody,
                                background: PatientTokens.mintCard,
                                accent: PatientTokens.primaryDark),
                          )),
                        box(SizedBox(
                            height: MediaQuery.paddingOf(context).bottom)),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// "Good morning, Amina", by the time of day in Kenya, with today's date
/// under it (premium layer, 2026-12-22). [now] is for tests.
String homeGreeting(AppLocalizations l10n, String first, DateTime now) {
  final hour = kenyaTime(now).hour;
  final named = first.isNotEmpty;
  if (hour >= 5 && hour < 12) {
    return named ? l10n.homeGreetMorning(first) : l10n.homeGreetMorningPlain;
  }
  if (hour >= 12 && hour < 17) {
    return named
        ? l10n.homeGreetAfternoon(first)
        : l10n.homeGreetAfternoonPlain;
  }
  return named ? l10n.homeGreetEvening(first) : l10n.homeGreetEveningPlain;
}

String _firstName(String? name) =>
    (name ?? '').trim().split(RegExp(r'\s+')).first;

class _GreetingCard extends StatelessWidget {
  const _GreetingCard({required this.name});
  final String? name;
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final first = _firstName(name);
    final now = DateTime.now();
    final date =
        DateFormat('EEEE d MMMM', l10n.localeName).format(kenyaTime(now));
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: GlassCard(
        hero: true,
        radius: 18,
        padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(homeGreeting(l10n, first, now),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 20,
                  height: 1.2,
                  letterSpacing: -.2,
                  fontWeight: FontWeight.w800,
                  color: PatientTokens.text)),
          const SizedBox(height: 2),
          Text(date,
              style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: PatientTokens.primaryDark)),
          const SizedBox(height: 4),
          Text(l10n.homeGreetingSub,
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: PatientTokens.greetingSub)),
        ]),
      ),
    );
  }
}

class _HeroBanner extends StatelessWidget {
  const _HeroBanner({required this.onExplore});
  final VoidCallback onExplore;
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    const headline = TextStyle(
        fontSize: 17,
        height: 1.4,
        fontWeight: FontWeight.w800,
        color: PatientTokens.navy);
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      constraints: const BoxConstraints(minHeight: 150),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: const LinearGradient(
              begin: Alignment.bottomLeft,
              end: Alignment.topRight,
              colors: [PatientTokens.heroSkyLight, PatientTokens.heroSky])),
      child: LayoutBuilder(builder: (context, constraints) {
        final artWidth = constraints.maxWidth * .40;
        final ring = constraints.maxWidth * .62;
        return Stack(children: [
          Positioned(
            right: -ring * .28,
            top: -ring * .30,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: RepaintBoundary(
                  child: CustomPaint(
                      size: Size.square(ring),
                      painter: const KenyanRingPainter(Color(0x40FFFFFF))),
                ),
              ),
            ),
          ),
          Positioned(
              left: 0,
              bottom: 0,
              top: 0,
              width: artWidth,
              child: const _HeroArt()),
          Padding(
            padding: EdgeInsets.fromLTRB(artWidth + 8, 14, 14, 12),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.homeHeroLine1, style: headline),
                  Text(l10n.homeHeroLine2, style: headline),
                  Text(l10n.homeHeroLine3, style: headline),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      onPressed: onExplore,
                      style: FilledButton.styleFrom(
                          backgroundColor: PatientTokens.heroCta,
                          foregroundColor: Colors.white,
                          minimumSize: const Size(0, 36),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          tapTargetSize: MaterialTapTargetSize.padded,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                          textStyle: const TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 12,
                              fontWeight: FontWeight.w700)),
                      child:
                          Text(l10n.homeHeroCta, textAlign: TextAlign.center),
                    ),
                  ),
                ]),
          ),
        ]);
      }),
    );
  }
}

/// The hero character: the product owner's high-resolution regeneration of
/// the reference's illustration, on a transparent background so it sits on
/// the banner gradient. Anchored bottom-left and never cropped at the head,
/// and still while Home scrolls (product owner, 2026-12-24).
class _HeroArt extends StatelessWidget {
  const _HeroArt();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Image.asset(
          'assets/illustrations/home_hero_girl.webp',
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          filterQuality: FilterQuality.medium,
          excludeFromSemantics: true,
        ),
      );
}

/// The nine modules as a 3 x 3 grid.
///
/// Given [available] (the screen height left below the banner), the three
/// rows share it equally so all nine cards are on screen with no scrolling;
/// each card's icon shrinks to its row and every label keeps its full size.
/// When a row cannot hold a full-size label (a very small screen or very
/// large system text), or offline, each row instead takes its tallest card's
/// natural height and Home scrolls.
class _ServiceGrid extends StatelessWidget {
  const _ServiceGrid({required this.nav, this.offline = false, this.available});
  final PatientShellNav nav;
  final double? available;

  static const _top = 12.0, _bottom = 10.0, _gap = 10.0;
  static const _maxRow = 136.0;

  /// Offline design: modules that need the network are greyed out and
  /// explain themselves when tapped; the two that work offline are marked.
  final bool offline;

  /// Row height of the fill-the-screen layout, or null when not legible.
  double? _fittedRow(BuildContext context) {
    final space = available;
    if (space == null || !space.isFinite) return null;
    final row = (space - _top - _bottom - 2 * _gap) / 3;
    if (row < AfyaServiceTile.minHeight(context)) return null;
    return row > _maxRow ? _maxRow : row;
  }

  @override
  Widget build(BuildContext context) {
    final modules = patientModules(context, nav);
    final fitted = _fittedRow(context);
    if (fitted != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, _top, 20, _bottom),
        child: LayoutBuilder(
            builder: (context, c) => Column(children: [
                  for (var row = 0; row < 3; row++)
                    Padding(
                      padding: EdgeInsets.only(bottom: row == 2 ? 0 : _gap),
                      child: SizedBox(
                        height: fitted,
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var col = 0; col < 3; col++) ...[
                                if (col > 0) const SizedBox(width: _gap),
                                Expanded(
                                    child: Appear(
                                        index: row * 3 + col,
                                        child: AfyaServiceTile(
                                            icon: modules[row * 3 + col].icon,
                                            color: modules[row * 3 + col].color,
                                            background: modules[row * 3 + col]
                                                .background,
                                            label: modules[row * 3 + col].label,
                                            labelWidth:
                                                (c.maxWidth - 2 * _gap) / 3 - 8,
                                            height: fitted,
                                            onTap: () => modules[row * 3 + col]
                                                .open(context)))),
                              ],
                            ]),
                      ),
                    ),
                ])),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, _top, 20, _bottom),
      // Measured here, outside the rows' IntrinsicHeight: each tile is a
      // third of the width less the two gaps, and its label has 4 px of
      // padding either side.
      child: LayoutBuilder(
          builder: (context, c) => Column(children: [
                for (var row = 0; row < 3; row++)
                  Padding(
                    padding: EdgeInsets.only(bottom: row == 2 ? 0 : 10),
                    child: IntrinsicHeight(
                      child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var col = 0; col < 3; col++) ...[
                              if (col > 0) const SizedBox(width: 10),
                              Expanded(
                                  child: Appear(
                                      index: row * 3 + col,
                                      child: AfyaServiceTile(
                                          icon: modules[row * 3 + col].icon,
                                          color: modules[row * 3 + col].color,
                                          background:
                                              modules[row * 3 + col].background,
                                          label: modules[row * 3 + col].label,
                                          labelWidth: (c.maxWidth - 20) / 3 - 8,
                                          enabled: !offline ||
                                              modules[row * 3 + col]
                                                  .availableOffline,
                                          badge: offline &&
                                                  modules[row * 3 + col]
                                                      .availableOffline
                                              ? AppLocalizations.of(context)
                                                  .offlineAvailable
                                              : null,
                                          onTap: () {
                                            final m = modules[row * 3 + col];
                                            if (offline &&
                                                !m.availableOffline) {
                                              ScaffoldMessenger.of(context)
                                                ..hideCurrentSnackBar()
                                                ..showSnackBar(SnackBar(
                                                    content: Text(AppLocalizations
                                                            .of(context)
                                                        .offlineNeedsInternet)));
                                            } else {
                                              m.open(context);
                                            }
                                          }))),
                            ],
                          ]),
                    ),
                  ),
              ])),
    );
  }
}

/// The frame of the "Your next step" card (H4): its heading, an optional
/// badge, a leading picture, a title with detail lines, and one action.
class _StepCard extends StatelessWidget {
  const _StepCard(
      {required this.leading,
      required this.title,
      required this.lines,
      required this.action,
      this.badge,
      this.heading,
      this.onClose});
  final Widget leading;
  final String title;
  final List<Widget> lines;
  final Widget action;
  final Widget? badge;

  /// Instead of "Your next step".
  final String? heading;

  /// Shows a close button.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Stack(children: [
        GlassCard(
          radius: 18,
          padding: const EdgeInsets.all(14),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                      color: PatientTokens.primary, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text((heading ?? l.homeNextStep).toUpperCase(),
                      style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: .9,
                          color: PatientTokens.primaryDark)),
                ),
              ),
              if (badge != null) badge!,
              // Room for the close button in the corner.
              if (onClose != null) const SizedBox(width: 34),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              color: PatientTokens.navy)),
                      ...lines,
                    ]),
              ),
            ]),
            const SizedBox(height: 12),
            action,
          ]),
        ),
        if (onClose != null)
          Positioned(
            top: 0,
            right: 0,
            child: IconButton(
                onPressed: onClose,
                tooltip: l.homeTipLater,
                icon: const Icon(Icons.close_rounded,
                    size: 20, color: PatientTokens.ink)),
          ),
      ]),
    );
  }
}

/// A small rounded badge on the card's heading row.
class _StepBadge extends StatelessWidget {
  const _StepBadge(this.text,
      {required this.fill, required this.line, required this.ink});
  final String text;
  final Color fill, line, ink;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: line)),
        child: Text(text,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: ink)),
      );
}

ButtonStyle _primaryStepButton() => FilledButton.styleFrom(
    backgroundColor: PatientTokens.primaryDark,
    minimumSize: const Size.fromHeight(46),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)));

/// Next step 1: a consultation inside its join window. The button opens the
/// waiting room, where joining stays gated by the server's join window; it
/// never starts a call directly.
class _UpcomingCard extends StatelessWidget {
  const _UpcomingCard({required this.appointment, required this.onOpen});
  final AppointmentSummaryDto appointment;
  final VoidCallback onOpen;

  String? _badge(AppLocalizations l) {
    if (appointment.hasActiveConsultation) return l.homeInProgress;
    // Server clock, not the device clock (clock skew must not move it).
    final now = appointment.join?.serverNow() ?? DateTime.now().toUtc();
    final minutes = appointment.startTime.toUtc().difference(now).inMinutes;
    if (minutes > 60) return null;
    return minutes <= 0 ? l.homeStartsNow : l.homeStartsInMin('$minutes');
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final a = appointment;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final video = a.modality == 'VIDEO';
    final badge = _badge(l);
    return _StepCard(
      badge: badge == null
          ? null
          : _StepBadge(badge,
              fill: const Color(0xFFCDEEDB),
              line: PatientTokens.primary,
              ink: PatientTokens.primaryDark),
      leading: DoctorPhotoAvatar(
          doctorId: a.doctorId,
          initials: a.doctorInitials,
          hasPhoto: a.hasPhoto,
          photoUpdatedAt: a.photoUpdatedAt,
          repo: DirectoryRepository(context.read<HomeCubit>().repo.api),
          radius: 26),
      title: a.doctorDisplayName,
      lines: [
        Text(a.primarySpecialty,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: PatientTokens.ink)),
        const SizedBox(height: 4),
        Text(
            '${DateFormat('EEE, d MMM y', locale).format(kenyaTime(a.startTime))}'
            '  •  ${formatTimeEat(a.startTime)}',
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
                color: PatientTokens.ink)),
      ],
      action: FilledButton.icon(
          onPressed: onOpen,
          icon: Icon(video
              ? Icons.videocam_rounded
              : Icons.chat_bubble_outline_rounded),
          label: Text(video ? l.homeJoinConsultation : l.homeOpenConsultation),
          style: _primaryStepButton()),
    );
  }
}

/// Next step 2: the reminder that rings next later today. Reminders live on
/// this device only, so nothing here comes from the server.
class _ReminderStep extends StatelessWidget {
  const _ReminderStep(
      {required this.reminder, required this.at, required this.onOpen});
  final Reminder reminder;
  final DateTime at;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final g = context.glass;
    final locale = Localizations.localeOf(context).toLanguageTag();
    return _StepCard(
      badge: _StepBadge(l.homeReminderDueToday,
          fill: PatientTokens.tileAmberBg,
          line: const Color(0xFFE0A21F),
          ink: const Color(0xFF7A4F06)),
      leading: const AfyaIconTile(
          icon: Icons.notifications_rounded,
          color: PatientTokens.tileAmber,
          background: PatientTokens.tileAmberBg,
          size: 48,
          square: true),
      title: reminder.title,
      lines: [
        Text(l.homeReminderTodayAt(DateFormat.jm(locale).format(at)),
            style: const TextStyle(
                fontSize: 13,
                fontFeatures: [FontFeature.tabularFigures()],
                color: PatientTokens.ink)),
      ],
      action: OutlinedButton(
        onPressed: onOpen,
        style: OutlinedButton.styleFrom(
            backgroundColor: g.selected,
            foregroundColor: g.selectedText,
            side: BorderSide(color: g.selectedLine),
            minimumSize: const Size.fromHeight(46),
            textStyle: const TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 15,
                fontWeight: FontWeight.w700),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(l.homeOpenReminders),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right_rounded, size: 20),
        ]),
      ),
    );
  }
}

/// Next step 3: someone who has never booked is offered a first booking.
/// One friendly suggestion, by name: book a consultation, or read about HIV.
class _TipCard extends StatefulWidget {
  const _TipCard(
      {required this.tip,
      required this.name,
      required this.onShown,
      required this.onOpen,
      required this.onClose});
  final HomeTip tip;
  final String name;
  final VoidCallback onShown, onOpen, onClose;

  @override
  State<_TipCard> createState() => _TipCardState();
}

class _TipCardState extends State<_TipCard> {
  @override
  void initState() {
    super.initState();
    widget.onShown();
  }

  (String, String) _words(AppLocalizations l) =>
      switch ((widget.tip.kind, widget.tip.wording)) {
        (HomeTipKind.firstConsult, _) => (
            l.homeFirstConsultTitle,
            l.homeFirstConsultBody
          ),
        (HomeTipKind.consult, 0) => (l.homeTipTalkTitle, l.homeTipTalkBody),
        (HomeTipKind.consult, 1) => (l.homeTipAskTitle, l.homeTipAskBody),
        (HomeTipKind.consult, _) => (l.homeTipFeelTitle, l.homeTipFeelBody),
        (HomeTipKind.learn, 0) => (l.homeTipReadTitle, l.homeTipReadBody),
        (HomeTipKind.learn, 1) => (l.homeTipKnowTitle, l.homeTipKnowBody),
        (HomeTipKind.learn, _) => (l.homeTipFactTitle, l.homeTipFactBody),
      };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final learn = widget.tip.kind == HomeTipKind.learn;
    final (title, body) = _words(l);
    return Appear(
      child: _StepCard(
        heading: widget.name.isEmpty
            ? l.homeTipForYou
            : l.homeTipForName(widget.name),
        onClose: widget.onClose,
        leading: AfyaIconTile(
            icon: learn ? Icons.menu_book_rounded : Icons.event_note_rounded,
            color: learn ? PatientTokens.tileGreen : PatientTokens.tileRed,
            background:
                learn ? PatientTokens.tileGreenBg : PatientTokens.tileRedBg,
            size: 48,
            square: true),
        title: title,
        lines: [
          const SizedBox(height: 2),
          Text(body,
              style: const TextStyle(
                  fontSize: 13, height: 1.4, color: PatientTokens.ink)),
        ],
        action: FilledButton.icon(
            onPressed: widget.onOpen,
            icon: Icon(
                learn ? Icons.menu_book_rounded : Icons.event_note_rounded),
            label: Text(learn
                ? l.homeTipReadButton
                : l.moduleBookConsultation.replaceAll('\n', ' ')),
            style: _primaryStepButton()),
      ),
    );
  }
}

/// Replaces the hero while the device has no connection (product owner's
/// offline design): what is wrong, what still works, and a retry. Drawn like
/// the hero (2026-12-22): the same girl, whole and anchored bottom-left so
/// she is never cropped, with a "no connection" speech bubble, on a quieter
/// sky.
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.onRetry});
  final Future<void> Function() onRetry;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFEAF3F7), Color(0xFFC4DDE8)])),
      child: LayoutBuilder(builder: (context, constraints) {
        final artWidth = constraints.maxWidth * .40;
        final ring = constraints.maxWidth * .62;
        const bubble = 46.0;
        return Stack(children: [
          Positioned(
            right: -ring * .28,
            top: -ring * .30,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: CustomPaint(
                    size: Size.square(ring),
                    painter: const KenyanRingPainter(Color(0x47FFFFFF))),
              ),
            ),
          ),
          Positioned(
              left: 0,
              bottom: 0,
              top: 0,
              width: artWidth,
              child: const _HeroArt()),
          Positioned(
              left: artWidth - bubble * .74,
              top: 8,
              child: const SpeechBubble(
                  icon: Icons.wifi_off_rounded, size: bubble)),
          Padding(
            padding:
                EdgeInsets.fromLTRB(artWidth + bubble * .26 + 12, 14, 14, 14),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l.offlineTitle,
                      style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: PatientTokens.navy)),
                  const SizedBox(height: 4),
                  Text(l.offlineBody,
                      style: const TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          color: PatientTokens.ink)),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                      label: Text(l.offlineTryAgain),
                      style: FilledButton.styleFrom(
                          backgroundColor: PatientTokens.primaryDark,
                          minimumSize: const Size(0, 42),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)))),
                ]),
          ),
        ]);
      }),
    );
  }
}
