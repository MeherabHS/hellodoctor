// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../education/education_library.dart';
import '../facilities/facility_library.dart';
import '../../../core/validation/programme_counties.dart';
import '../../../core/widgets/appear.dart';
import 'dart:async';
import 'dart:math' as math;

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
/// card, hero banner and the tiles of the nine modules ([_ServiceGrid]).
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
    final cubit = context.read<HomeCubit>();
    final pending = !offline && cubit.awaitingStep;
    final saved = pending ? home.nextUpcoming : null;
    if (saved != null &&
        saved.startTime.difference(DateTime.now()).inMinutes < 15) {
      // Most likely this one: its size only, as the saved copy is never shown.
      return _UpcomingCard(appointment: saved, pending: true, onOpen: () {});
    }
    if (!offline &&
        cubit.mayAskCounty &&
        (context.read<ProfileCubit>().state.profile?.asksCounty ?? false)) {
      return _CountyStep(pending: pending, onClose: cubit.putCountyAway);
    }
    final tip = offline
        ? null
        : pending
            // The likely one, for its size only.
            ? HomeTip.forTurn(home.tipTurn ?? 0,
                neverBooked: false, hasUpcoming: home.nextUpcoming != null)
            : home.tip;
    if (tip != null) {
      return _TipCard(
          tip: tip,
          pending: pending,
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
                        box(GreetingCard(name: name)),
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
                            builder: (context, sc) => box(ListenableBuilder(
                                listenable: Listenable.merge([
                                  EducationLibrary.library.ready,
                                  FacilityLibrary.library.ready
                                ]),
                                builder: (_, __) => _ServiceGrid(
                                    nav: widget.nav,
                                    offline: offline,
                                    available: offline
                                        ? null
                                        : sc.viewportMainAxisExtent -
                                            sc.precedingScrollExtent -
                                            MediaQuery.paddingOf(context)
                                                .bottom)))),
                        if (offline)
                          box(Padding(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
                            child: ListenableBuilder(
                                listenable: Listenable.merge([
                                  EducationLibrary.library.ready,
                                  FacilityLibrary.library.ready
                                ]),
                                builder: (context, _) {
                                  final l = AppLocalizations.of(context);
                                  return AfyaInfoCard(
                                      icon: Icons.info_outline_rounded,
                                      title: l.offlineLimitedTitle,
                                      body: EducationLibrary
                                                  .library.ready.value &&
                                              FacilityLibrary
                                                  .library.ready.value
                                          ? l.offlineLimitedBodyLibrary
                                          : l.offlineLimitedBody,
                                      background: PatientTokens.mintCard,
                                      accent: PatientTokens.primaryDark);
                                }),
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

@visibleForTesting
class GreetingCard extends StatelessWidget {
  const GreetingCard({super.key, required this.name, this.now});
  final String? name;

  /// For tests; otherwise the present time.
  final DateTime? now;
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final first = _firstName(name);
    final now = this.now ?? DateTime.now();
    final date =
        DateFormat('EEEE d MMMM', l10n.localeName).format(kenyaTime(now));
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, PatientTokens.cardGap, 20, 0),
      child: GlassCard(
        hero: true,
        padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // "Habari za asubuhi, Christopher" needs two lines, and three with
          // large text.
          Text(homeGreeting(l10n, first, now),
              maxLines: 3,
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
                  fontSize: 13,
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
      margin: const EdgeInsets.fromLTRB(20, PatientTokens.cardGap, 20, 0),
      constraints: const BoxConstraints(minHeight: 150),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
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
                      painter: const KenyanRingPainter(Color(0x24FFFFFF))),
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

/// The nine modules on four rows (Design 2, product owner, 2026-12-26): HIV
/// Prevention first and in full colour, as Book Consultation is, and the
/// others softly tinted around them.
///
/// Given [available] (the screen height left below the banner), the rows
/// share it when every picture keeps at least the size it had before;
/// otherwise the pictures take their own size and Home scrolls. Labels always
/// keep their full size.
class _ServiceGrid extends StatelessWidget {
  const _ServiceGrid({required this.nav, this.offline = false, this.available});
  final PatientShellNav nav;
  final double? available;

  static const _gap = PatientTokens.cardGap;
  static const _rows = homeTileRows;

  /// Offline design: modules that need the network are greyed out and
  /// explain themselves when tapped; those that work offline are marked.
  final bool offline;

  static AfyaTileLook _look(String id) => homeTileLook(id);

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final modules = {for (final m in patientModules(context, nav)) m.id: m};
    void open(PatientModule m) {
      if (!offline || m.availableOffline) return m.open(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l.offlineNeedsInternet)));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, _gap, 20, _gap),
      child: LayoutBuilder(builder: (context, c) {
        final third = (c.maxWidth - 2 * _gap) / 3;
        final rest = AfyaServiceTile.restFor(
            context,
            modules.values
                .where((m) => _look(m.id) == AfyaTileLook.small)
                .map((m) => m.label),
            third);
        final share = available == null
            ? 0.0
            : (available! - 2 * _gap - (_rows.length - 1) * _gap) /
                    _rows.length -
                rest;
        final icon = share >= AfyaServiceTile.minIcon
            ? math.min(share, AfyaServiceTile.maxIcon)
            : AfyaServiceTile.restIcon;
        var turn = 0;
        Widget tile(PatientModule m, double width) => SizedBox(
            width: width,
            child: Appear(
                index: turn++,
                child: AfyaServiceTile(
                    art: m.id,
                    tint: m.tint,
                    label: m.label,
                    subtitle: m.id == 'book' ? l.homeBookLine : null,
                    look: _look(m.id),
                    width: width,
                    iconSize: icon,
                    enabled: !offline || m.availableOffline,
                    onTap: () => open(m))));
        return Column(children: [
          for (final (i, row) in _rows.indexed) ...[
            if (i > 0) const SizedBox(height: _gap),
            SizedBox(
                height: rest + icon,
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (k, id) in row.indexed) ...[
                        if (k > 0) const SizedBox(width: _gap),
                        tile(
                            modules[id]!,
                            _look(id) == AfyaTileLook.small
                                ? third
                                : 2 * third + _gap),
                      ],
                    ])),
          ],
        ]);
      }),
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
      this.onClose,
      this.pending = false});

  /// Only the card's own shape, in the size of all this, until it is known.
  final bool pending;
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
      padding: const EdgeInsets.fromLTRB(20, PatientTokens.cardGap, 20, 0),
      child: Stack(children: [
        GlassCard(
          padding: const EdgeInsets.all(14),
          child: _StepPending(
              on: pending,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                              color: PatientTokens.primary,
                              shape: BoxShape.circle)),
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
                  ])),
        ),
        if (onClose != null && !pending)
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

/// Soft bars where the card's words will be; [child] only gives the size.
class _StepPending extends StatelessWidget {
  const _StepPending({required this.on, required this.child});
  final bool on;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!on) return child;
    Widget bar(double width, double height, [double radius = 6]) =>
        FractionallySizedBox(
            widthFactor: width,
            alignment: Alignment.centerLeft,
            child: Container(
                height: height,
                decoration: BoxDecoration(
                    color: PatientTokens.primary.withValues(alpha: .09),
                    borderRadius: BorderRadius.circular(radius))));
    return Stack(children: [
      Visibility(
          visible: false,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: child),
      Positioned.fill(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        bar(.34, 12),
        const SizedBox(height: 14),
        Row(children: [
          SizedBox(width: 56, child: bar(1, 56, 16)),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                bar(.8, 14),
                const SizedBox(height: 9),
                bar(.95, 11),
              ])),
        ]),
        const Spacer(),
        bar(1, 46, 14),
      ])),
    ]);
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
  const _UpcomingCard(
      {required this.appointment, required this.onOpen, this.pending = false});
  final AppointmentSummaryDto appointment;

  /// See [_StepCard.pending].
  final bool pending;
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
      pending: pending,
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
      leading: const AfyaTileArt('reminders', size: 56),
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
      this.pending = false,
      required this.onShown,
      required this.onOpen,
      required this.onClose});
  final HomeTip tip;
  final String name;

  /// Which card it will be is not known yet; see [_StepCard.pending].
  final bool pending;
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

  @override
  void didUpdateWidget(_TipCard old) {
    super.didUpdateWidget(old);
    if (old.pending && !widget.pending) widget.onShown();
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
        pending: widget.pending,
        leading: AfyaTileArt(learn ? 'prevention' : 'book', size: 56),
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

/// Asks an account from before the question for its county, once. It comes
/// with the profile that Home has already loaded, so it costs no request.
class _CountyStep extends StatelessWidget {
  const _CountyStep({required this.pending, required this.onClose});
  final bool pending;
  final VoidCallback onClose;

  Future<void> _save(BuildContext context, String county) async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = AppLocalizations.of(context).authUnableToSaveProfile;
    final profile = context.read<ProfileCubit>();
    if (await profile.save(county: county)) return;
    messenger
        .showSnackBar(SnackBar(content: Text(profile.state.error ?? failed)));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final saving = context.select((ProfileCubit c) => c.state.saving);
    return Appear(
      child: _StepCard(
        heading: l.countyAskHeading,
        onClose: onClose,
        pending: pending,
        leading: const Icon(Icons.location_on_rounded,
            size: 44, color: PatientTokens.primary),
        title: l.countyAskTitle,
        lines: [
          const SizedBox(height: 2),
          Text(l.countyAskBody,
              style: const TextStyle(
                  fontSize: 13, height: 1.4, color: PatientTokens.ink)),
        ],
        action: Row(children: [
          for (final county in programmeCounties) ...[
            if (county != programmeCounties.first) const SizedBox(width: 10),
            Expanded(
                child: FilledButton(
                    key: ValueKey('home-county-$county'),
                    onPressed: saving ? null : () => _save(context, county),
                    style: _primaryStepButton(),
                    child: Text(county))),
          ],
        ]),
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
      margin: const EdgeInsets.fromLTRB(20, PatientTokens.cardGap, 20, 0),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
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
                    painter: const KenyanRingPainter(Color(0x29FFFFFF))),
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
