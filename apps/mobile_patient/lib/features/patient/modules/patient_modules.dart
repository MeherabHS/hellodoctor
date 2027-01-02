// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/theme/tokens.dart';
import '../../../core/widgets/afya_widgets.dart';
import '../../../core/widgets/glass.dart';
import '../../../l10n/app_localizations.dart';
import '../blogs/blogs_repository.dart';
import '../booking/booking_repository.dart';
import '../consultation/consultation_history_page.dart';
import '../directory/patient_directory_page.dart';
import '../education/education_library.dart';
import '../facilities/facility_directory_page.dart';
import '../facilities/facility_library.dart';
import '../facilities/facility_repository.dart';
import '../home/brand_header.dart';
import '../home/home_cubit.dart';
import '../peer/peer_repository.dart';
import '../profile/family_profiles_cubit.dart';
import '../profile/profile_cubit.dart';
import '../qna/qna_repository.dart';
import '../reminders/reminders_page.dart';
import '../vault/vault_repository.dart';
import 'module_screens.dart';
import '../../../core/widgets/appear.dart';

/// Callbacks into `PatientShell` for destinations that are tabs rather than
/// pushed routes.
class PatientShellNav {
  const PatientShellNav(
      {required this.openServices,
      required this.openMessages,
      required this.openProfile,
      required this.select});
  final VoidCallback openServices, openMessages, openProfile;

  /// Selects a tab by index (0 Home, 1 Services, 2 Messages, 3 Profile).
  final ValueChanged<int> select;
}

/// One of the nine approved Patient modules, in the approved order
/// (v2.1 brief section 15.1).
class PatientModule {
  const PatientModule(
      {required this.id,
      required this.tint,
      required this.label,
      required this.description,
      required this.open,
      this.availableOffline = false,
      this.group});

  /// Its name for [openModule], and of its picture ([AfyaTileArt]).
  final String id;

  /// The soft colour of its tile on Home; the full colour of the two that are
  /// set in colour there (HIV Prevention and Book Consultation).
  final Color tint;
  final String label, description;
  final void Function(BuildContext context) open;

  /// Works without a connection: Reminders are stored on the device, Health
  /// Records has an offline cache; the articles of HIV Prevention & Sexual
  /// Health Education and the facilities are on the phone once fetched.
  final bool availableOffline;

  /// Its heading on the Services tab; `null` for More, listed last.
  final ServiceGroup? group;
}

/// Headings on the Services tab (premium layer S2, 2026-12-22), in order.
enum ServiceGroup { care, learn, support }

/// How the nine modules lie on Home (Design 2, product owner, 2026-12-26):
/// HIV Prevention first and in full colour, as Book Consultation is. The tour
/// after sign-in shows the same cards in the same places.
const homeTileRows = [
  ['prevention', 'support_chat'],
  ['peer', 'book'],
  ['reminders', 'records', 'facilities'],
  ['videos', 'more'],
];

AfyaTileLook homeTileLook(String id) => switch (id) {
      'prevention' || 'book' => AfyaTileLook.feature,
      'videos' => AfyaTileLook.wide,
      _ => AfyaTileLook.small,
    };

/// Opens a module by its [PatientModule.id] from a tab context, exactly as
/// its tile does (the Home "next step" card).
void openModule(BuildContext context, PatientShellNav nav, String id) =>
    patientModules(context, nav).firstWhere((m) => m.id == id).open(context);

/// The single source of the nine modules and where each one leads. Home and
/// Services both render this list, so a module has exactly one entry point.
///
/// Modules whose feature has no backend (Peer Navigator, Reminders,
/// Facilities, Videos) open an explicit unavailable state: no sample data and
/// no control that pretends to work.
List<PatientModule> patientModules(BuildContext context, PatientShellNav nav) {
  final l = AppLocalizations.of(context);
  void push(BuildContext c, Widget page) =>
      Navigator.of(c).push(MaterialPageRoute(builder: (_) => page));
  return [
    PatientModule(
        id: 'prevention',
        tint: const Color(0xFF0A6E53),
        label: l.moduleHivPrevention,
        group: ServiceGroup.learn,
        description: l.moduleHivPreventionDesc,
        availableOffline: EducationLibrary.library.ready.value,
        open: (c) => openEducation(c, nav)),
    PatientModule(
        id: 'support_chat',
        tint: const Color(0xFFFFB4A4),
        label: l.moduleSupportChat,
        group: ServiceGroup.support,
        description: l.moduleSupportChatDesc,
        open: (c) => push(
            c,
            SupportChatPage(
                nav: nav,
                repo: QnaRepository(c.read<HomeCubit>().repo.api),
                familyProfilesCubit: c.read<FamilyProfilesCubit>()))),
    PatientModule(
        id: 'book',
        tint: const Color(0xFF0C6478),
        label: l.moduleBookConsultation,
        group: ServiceGroup.care,
        description: l.moduleBookConsultationDesc,
        open: (c) {
          final homeRepo = c.read<HomeCubit>().repo;
          final family = c.read<FamilyProfilesCubit>();
          // The landing shows the patient's upcoming consultation, so it is
          // given the session-scoped cubits it reads (a pushed route sits
          // outside the tab's provider scope).
          push(
              c,
              MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: c.read<HomeCubit>()),
                    BlocProvider.value(value: family),
                    BlocProvider.value(value: c.read<ProfileCubit>()),
                  ],
                  child: VideoConsultationPage(
                      nav: nav,
                      onFindDoctor: (modality) => push(
                          c,
                          PatientDirectoryPage(
                              api: homeRepo.api,
                              cache: homeRepo.cache,
                              connectivity: homeRepo.connectivity!,
                              familyProfilesCubit: family,
                              initialModality: modality)),
                      onHistory: () => push(
                          c,
                          ConsultationHistoryPage(
                              repo: BookingRepository(homeRepo.api,
                                  connectivity: homeRepo.connectivity),
                              familyProfilesCubit: family,
                              myUserId: c
                                  .read<ProfileCubit>()
                                  .state
                                  .profile
                                  ?.userId)))));
        }),
    PatientModule(
        id: 'peer',
        tint: const Color(0xFFFFCDA0),
        label: l.modulePeerNavigator,
        group: ServiceGroup.support,
        description: l.modulePeerNavigatorDesc,
        open: (c) {
          final homeRepo = c.read<HomeCubit>().repo;
          push(
              c,
              PeerNavigatorPage(
                  nav: nav,
                  repo: PatientPeerRepository(homeRepo.api,
                      connectivity: homeRepo.connectivity),
                  bookingRepo: BookingRepository(homeRepo.api,
                      connectivity: homeRepo.connectivity),
                  myUserId: c.read<ProfileCubit>().state.profile?.userId,
                  familyProfilesCubit: c.read<FamilyProfilesCubit>()));
        }),
    PatientModule(
        id: 'reminders',
        tint: const Color(0xFFFFDF94),
        label: l.moduleReminders,
        group: ServiceGroup.care,
        description: l.moduleRemindersDesc,
        availableOffline: true,
        open: (c) async {
          // Reminders are stored per account, so the account id is required.
          final userId = await profileUserId(c);
          if (userId != null && c.mounted) {
            push(c, RemindersPage(nav: nav, userId: userId));
          }
        }),
    PatientModule(
        id: 'records',
        tint: const Color(0xFF7FDDBB),
        label: l.moduleHealthRecords,
        group: ServiceGroup.care,
        description: l.moduleHealthRecordsDesc,
        availableOffline: true,
        open: (c) {
          final homeRepo = c.read<HomeCubit>().repo;
          push(
              c,
              HealthRecordsHubPage(
                  nav: nav,
                  repo: VaultRepository(homeRepo.api,
                      cache: homeRepo.cache,
                      connectivity: homeRepo.connectivity),
                  familyProfilesCubit: c.read<FamilyProfilesCubit>()));
        }),
    PatientModule(
        id: 'videos',
        tint: const Color(0xFFCDB6F7),
        label: l.moduleVideosQuizzes,
        group: ServiceGroup.learn,
        description: l.moduleVideosQuizzesDesc,
        open: (c) => openEducation(c, nav, initialTab: 1)),
    PatientModule(
        id: 'facilities',
        tint: const Color(0xFF9ADCE8),
        label: l.moduleFacilities,
        group: ServiceGroup.care,
        description: l.moduleFacilitiesDesc,
        availableOffline: FacilityLibrary.library.ready.value,
        open: (c) {
          final api = c.read<HomeCubit>().repo.api;
          unawaited(FacilityLibrary.refresh(api));
          push(
              c,
              FacilityDirectoryPage(
                  repo: FacilityRepository(api),
                  nav: nav,
                  appHeader: AppHeaderDeps.of(c, nav)));
        }),
    PatientModule(
        id: 'more',
        tint: const Color(0xFFBFE6D5),
        label: l.moduleMore,
        description: l.moduleMoreDesc,
        open: (c) => push(c, MorePage(nav: nav))),
  ];
}

/// Opens the education hub (panel 2). `context` must be a tab context under
/// `_SignedInRoot`'s providers: the `ApiClient` is read off `HomeCubit`'s
/// repository, as the previous Home and Services pages did.
void openEducation(BuildContext context, PatientShellNav nav,
    {int initialTab = 0}) {
  final repo = BlogsRepository(context.read<HomeCubit>().repo.api);
  unawaited(EducationLibrary.refresh(repo));
  Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => EducationHubPage(
          nav: nav,
          repo: repo,
          initialTab: initialTab,
          appHeader: AppHeaderDeps.of(context, nav))));
}

/// Honest state for a module with no backend yet. It shows the module's own
/// icon and name and says plainly that nothing here is active.
class ModuleUnavailablePage extends StatelessWidget {
  const ModuleUnavailablePage(
      {super.key,
      required this.title,
      required this.icon,
      required this.color,
      required this.background});
  final String title;
  final IconData icon;
  final Color color, background;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final flat = title.replaceAll('\n', ' ');
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      body: SafeArea(
        child: Column(children: [
          AfyaBackHeader(flat),
          Expanded(
            child: Appear(
                child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(28),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AfyaIconTile(
                      icon: icon,
                      color: color,
                      background: background,
                      size: 84),
                  const SizedBox(height: 20),
                  Text(l.moduleUnavailableTitle,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: PatientTokens.text)),
                  const SizedBox(height: 8),
                  Text(l.moduleUnavailableBody(flat),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 14,
                          height: 1.45,
                          color: PatientTokens.textSub)),
                  const SizedBox(height: 22),
                  OutlinedButton(
                      onPressed: () => Navigator.maybePop(context),
                      child: Text(l.moduleUnavailableBack)),
                ]),
              ),
            )),
          ),
        ]),
      ),
    );
  }
}

/// "More" (module 9): exactly three destinations per the v2.1 brief.
class MorePage extends StatelessWidget {
  const MorePage({super.key, required this.nav});
  final PatientShellNav nav;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      body: SafeArea(
        child: Column(children: [
          AfyaBackHeader(l.moduleMore),
          Expanded(
            child: Appear(
                child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              children: [
                AfyaModuleRow(
                    icon: Icons.person_rounded,
                    color: PatientTokens.tileGreen,
                    background: PatientTokens.tileGreenBg,
                    title: l.moreProfileSettings,
                    onTap: () {
                      Navigator.of(context).pop();
                      nav.openProfile();
                    }),
                AfyaModuleRow(
                    icon: Icons.support_agent_rounded,
                    color: PatientTokens.tileBlue,
                    background: PatientTokens.tileBlueBg,
                    title: l.moreHelpSupport,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => ModuleUnavailablePage(
                            title: l.moreHelpSupport,
                            icon: Icons.support_agent_rounded,
                            color: PatientTokens.tileBlue,
                            background: PatientTokens.tileBlueBg)))),
                AfyaModuleRow(
                    icon: Icons.lock_rounded,
                    color: PatientTokens.tilePurple,
                    background: PatientTokens.tilePurpleBg,
                    title: l.morePrivacyPolicies,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => PrivacySecurityPage(nav: nav)))),
              ],
            )),
          ),
        ]),
      ),
    );
  }
}

/// Icon tile + title (+ subtitle) + chevron on a soft white card.
class AfyaModuleRow extends StatelessWidget {
  const AfyaModuleRow(
      {super.key,
      required IconData this.icon,
      required Color this.color,
      required Color this.background,
      required this.title,
      required this.onTap,
      this.subtitle})
      : art = null;

  /// With one of the app's own pictures ([AfyaTileArt]).
  const AfyaModuleRow.art(
      {super.key,
      required String this.art,
      required this.title,
      required this.onTap,
      this.subtitle})
      : icon = null,
        color = null,
        background = null;
  final String? art;
  final IconData? icon;
  final Color? color, background;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: GlassCard(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
          onTap: onTap,
          child: Row(children: [
            if (art case final art?)
              AfyaTileArt(art, size: 54)
            else
              AfyaIconTile(
                  icon: icon!,
                  color: color!,
                  background: background!,
                  size: 44,
                  square: true),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title.replaceAll('\n', ' '),
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: PatientTokens.text)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!,
                          style: const TextStyle(
                              fontSize: 13,
                              height: 1.35,
                              color: PatientTokens.textSub)),
                    ],
                  ]),
            ),
            Icon(Icons.chevron_right_rounded,
                color: PatientTokens.navInactive.withValues(alpha: .55)),
          ]),
        ),
      );
}

/// The signed-in account's id, loading the profile first if it has not
/// loaded yet (it reads its cache, so this works offline once it has loaded
/// before). If it still cannot load, says so and returns null (bug audit
/// F24: the Reminders tile silently did nothing).
Future<String?> profileUserId(BuildContext context) async {
  final profiles = context.read<ProfileCubit>();
  String? idOf(ProfileState s) {
    final id = s.profile?.userId;
    return id == null || id.isEmpty ? null : id;
  }

  final now = idOf(profiles.state);
  if (now != null) return now;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final notLoaded = AppLocalizations.of(context).profileNotLoadedYet;
  final settled = profiles.stream
      .firstWhere((s) => idOf(s) != null || (!s.loading && s.error != null))
      .timeout(const Duration(seconds: 20), onTimeout: () => profiles.state);
  unawaited(profiles.load());
  final id = idOf(await settled);
  if (id == null) messenger?.showSnackBar(SnackBar(content: Text(notLoaded)));
  return id;
}
