// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'core/device/device_settings.dart';
import 'core/notifications/local_notification_service.dart';
import 'core/notifications/unread_chats.dart';
import 'core/notifications/notification_taps.dart';
import 'features/notifications/notification_navigation.dart';
// ignore_for_file: prefer_const_constructors, prefer_const_literals_to_create_immutables, use_build_context_synchronously
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';

import 'core/cache/offline_documents.dart';
import 'core/cache/saved_content.dart';
import 'core/cache/saved_photos.dart';
import 'features/onboarding/onboarding_page.dart';
import 'core/cache/patient_cache_store.dart';
import 'core/l10n/locale_controller.dart';
import 'core/network/api_client.dart';
import 'core/media/first_photo.dart';
import 'core/network/chat_live.dart';
import 'core/network/screen_refresh.dart';
import 'core/network/client_error_reporter.dart';
import 'core/notifications/push_notification_service.dart';
import 'core/network/connectivity_service.dart';
import 'core/theme/calm_scroll.dart';
import 'core/theme/tokens.dart';
import 'core/widgets/afya_bottom_nav.dart';
import 'core/widgets/patient_splash.dart';
import 'core/widgets/ready_artwork.dart';
import 'core/widgets/startup_error_page.dart';
import 'features/auth/auth_cubit.dart';
import 'features/auth/auth_entry_page.dart';
import 'features/auth/profile_completion_page.dart';
import 'features/notifications/notification_cubit.dart';
import 'features/notifications/notification_repository.dart';
import 'features/patient/blogs/blogs_repository.dart';
import 'features/patient/booking/booking_repository.dart';
import 'features/patient/consultation/call_again.dart';
import 'features/patient/chat/chat_repository.dart';
import 'features/patient/chat/patient_chat_list_page.dart';
import 'features/patient/peer/peer_repository.dart';
import 'features/patient/education/education_library.dart';
import 'features/patient/facilities/facility_library.dart';
import 'features/patient/first_pages.dart';
import 'features/patient/home/home_cubit.dart';
import 'features/patient/home/home_repository.dart';
import 'features/patient/home/home_tips.dart';
import 'features/patient/home/patient_home_page.dart';
import 'features/patient/modules/patient_modules.dart';
import 'features/patient/profile/family_profiles_cubit.dart';
import 'features/patient/profile/family_profiles_repository.dart';
import 'features/patient/profile/patient_profile_page.dart';
import 'features/patient/profile/profile_cubit.dart';
import 'features/patient/profile/profile_repository.dart';
import 'features/patient/reminders/reminders_cubit.dart';
import 'features/patient/reminders/reminders_page.dart';
import 'features/patient/reminders/reminder_services.dart';
import 'features/patient/services/patient_services_page.dart';
import 'l10n/app_localizations.dart';
import 'core/l10n/api_text.dart';
import 'core/l10n/app_words.dart';

export 'core/widgets/afya_bottom_nav.dart' show PatientBottomNav;

/// Root widget of the Patient app.
///
/// Wires the same service-construction / startup-error-recovery pattern as
/// `apps/mobile`'s `HelloDoctorApp` (session restore via `AuthCubit.restore`,
/// a `StartupErrorPage` fallback if service construction itself throws, a
/// foreground-resume session revalidation). `LocaleController`
/// (English/Swahili) is new plumbing the Doctor app has no equivalent of.
class HelloDoctorPatientApp extends StatefulWidget {
  const HelloDoctorPatientApp({super.key, this.apiClientFactory});

  /// Allows integration tests to exercise the real app/session navigator using
  /// a controlled transport, while keeping the same secure storage and cubits.
  final ApiClient Function(TokenStore store)? apiClientFactory;
  @override
  State<HelloDoctorPatientApp> createState() => _AppState();
}

class _AppState extends State<HelloDoctorPatientApp>
    with WidgetsBindingObserver {
  SecureTokenStore? secureStore;
  PatientCacheStore? cache;
  ConnectivityService? connectivity;
  ApiClient? api;
  AuthCubit? auth;
  LocaleController? locale;
  // Set only if wiring up the services above throws (e.g. a misconfigured
  // backend address). Building a bare widget tree here — rather than letting
  // the exception propagate out of initState — is what keeps a startup
  // failure from rendering as an unexplained blank screen on a real device.
  Object? _startupError;
  Timer? _incidentRetryTimer;
  StreamSubscription<AuthState>? _authSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initializeServices();
  }

  /// Renews a session that ran out, or is about to, while the app was in the
  /// background, so the first screen does not start with a refused request.
  /// One ended elsewhere (logout, admin action) is noticed by the next
  /// request, which the server refuses.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(auth?.confirmSignOuts());
    if (auth?.state is SignedIn) {
      api
          ?.renewIfDue()
          .then((_) => ClientErrorReporter.current?.flushStartup())
          .catchError((_) {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ClientErrorReporter.current = null;
    _incidentRetryTimer?.cancel();
    _authSubscription?.cancel();
    auth?.close();
    api?.dispose();
    connectivity?.dispose();
    super.dispose();
  }

  void _initializeServices() {
    ClientErrorReporter.current = null;
    // Dispose anything a previous failed attempt partially constructed
    // before retrying, so a tapped "Try again" can't leak sockets/listeners.
    _incidentRetryTimer?.cancel();
    _authSubscription?.cancel();
    auth?.close();
    api?.dispose();
    connectivity?.dispose();
    try {
      secureStore = SecureTokenStore();
      cache = PatientCacheStore(secureStore!);
      // Offline Health Records: encrypted document copies, wiped at sign-out.
      OfflineDocuments.configure(secureStore!);
      SavedPhotos.configure(secureStore!);
      SavedContent.configure(secureStore!);
      FirstPhoto.current = FirstPhoto(secureStore!);
      EducationLibrary.library.configure(secureStore!);
      FacilityLibrary.library.configure(secureStore!);
      connectivity = ConnectivityService.current = ConnectivityService();
      api = widget.apiClientFactory?.call(secureStore!) ??
          ApiClient(tokenStore: secureStore);
      ClientErrorReporter.current = ClientErrorReporter(api!,
          authenticated: () => auth?.state is SignedIn);
      ClientErrorReporter.current!.loadBuildMetadata();
      auth = AuthCubit(api!, cache: cache);
      locale = LocaleController(secureStore!)..load();
      // Failure texts from the network layer follow the chosen language.
      ApiException.translate =
          (text) => apiText(lookupAppLocalizations(locale!.locale), text);
      currentWords = () => lookupAppLocalizations(locale!.locale);
      // Signed out, a choice stays pending until sign-in.
      locale!.bindBackendSync((languageCode) => auth?.state is SignedIn
          ? NotificationRepository(api!).syncLanguage(languageCode)
          : Future<void>.error(StateError('signed out')));
      _authSubscription = auth!.stream.listen((state) {
        _incidentRetryTimer?.cancel();
        // Live chat nudges run only while signed in.
        if (state is SignedIn) {
          ChatLive.current ??= ChatLive(api!)..start();
        } else if (state is! SessionRestoring) {
          unawaited(ChatLive.current?.stop());
          ChatLive.current = null;
        }
        if (state is SignedIn) {
          // A language picked while signed out reaches the account.
          unawaited(locale?.tellAccount());
          unawaited(ClientErrorReporter.current?.flushStartup());
          _incidentRetryTimer =
              Timer.periodic(const Duration(seconds: 30), (_) {
            if (WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed) {
              unawaited(ClientErrorReporter.current?.flushStartup());
            }
          });
        }
      });
      unawaited(auth!.restore().then((_) => auth?.confirmSignOuts()));
      _startupError = null;
    } catch (error, stack) {
      unawaited(ClientErrorReporter.captureStartup(error, stack));
      _startupError = error;
    }
  }

  @override
  Widget build(BuildContext context) {
    final startupError = _startupError;
    if (startupError != null) {
      return StartupErrorPage(
          error: startupError, onRetry: () => setState(_initializeServices));
    }
    return ListenableBuilder(
      listenable: locale!,
      builder: (context, _) => ChangeNotifierProvider<LocaleController>.value(
        value: locale!,
        child: BlocProvider.value(
          value: auth!,
          child: BlocBuilder<AuthCubit, AuthState>(builder: (context, state) {
            Widget application(Widget home) => MaterialApp(
                  scrollBehavior: const CalmScrollBehavior(),
                  navigatorObservers: [screenRouteObserver],
                  // A changed home does not dismiss routes pushed above it.
                  // Recreate the Navigator only at the authentication boundary:
                  // OTP disappears on sign-in, protected routes on sign-out.
                  key: ValueKey(state is SignedIn),
                  debugShowCheckedModeBanner: false,
                  theme: PatientTokens.theme(),
                  locale: locale!.locale,
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  // A weak phone is treated as if Android's "remove
                  // animations" were on.
                  builder: (context, child) => ValueListenableBuilder(
                      valueListenable: DeviceSettings.weakPhone,
                      child: child,
                      builder: (context, weak, child) {
                        final media = MediaQuery.of(context);
                        return MediaQuery(
                            data: media.copyWith(
                                disableAnimations:
                                    media.disableAnimations || weak),
                            child: AnnotatedRegion<SystemUiOverlayStyle>(
                                value: patientOverlayStyle(), child: child!));
                      }),
                  home: home,
                );
            if (state is SignedIn) {
              // Right after sign-in or account creation: onboarding, once
              // per account on this phone (product owner, 2026-11-21).
              return application(OnboardingGate(
                store: secureStore!,
                child: _SignedInRoot(
                  api: api!,
                  store: secureStore!,
                  cache: cache!,
                  connectivity: connectivity!,
                ),
              ));
            }
            return application(state is SessionRestoring
                ? const PatientSplash()
                : AuthEntryPage(auth: auth!));
          }),
        ),
      ),
    );
  }
}

/// Owns the cross-screen cubits a signed-in patient session needs
/// (`ProfileCubit`, `HomeCubit`, `FamilyProfilesCubit` today; more land
/// alongside their own milestones) and the one-time profile-completion gate:
/// a freshly OTP-logged-in account still carries the placeholder
/// `patient_profiles` row (`PatientProfileDto.isPlaceholder`) until
/// corrected, so this loads the real profile once before deciding whether to
/// show [ProfileCompletionPage] or the real [PatientShell].
///
/// `FamilyProfilesCubit` lives here, not inside `PatientHomePage` or
/// `PatientProfilePage`, specifically so the "active profile" it owns
/// survives switching between the Home and Account tabs (§5b
/// multi-profile/family support) — it is torn down only when this whole
/// signed-in subtree is, i.e. on logout.
class _SignedInRoot extends StatefulWidget {
  const _SignedInRoot({
    required this.api,
    required this.store,
    required this.cache,
    required this.connectivity,
  });
  final ApiClient api;
  final TokenStore store;
  final PatientCacheStore cache;
  final ConnectivityService connectivity;

  @override
  State<_SignedInRoot> createState() => _SignedInRootState();
}

class _SignedInRootState extends State<_SignedInRoot>
    with WidgetsBindingObserver {
  late final ProfileRepository _profileRepo;
  late final ProfileCubit _profileCubit;
  late final HomeCubit _homeCubit;
  late final FamilyProfilesCubit _familyProfilesCubit;
  late final NotificationCubit _notificationCubit;
  late final PushNotificationService _pushService;
  final _reminders = ReminderSession();
  StreamSubscription<String?>? _reminderStart;
  bool _completionHandled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _profileRepo = ProfileRepository(widget.api,
        cache: widget.cache, connectivity: widget.connectivity);
    _profileCubit =
        ProfileCubit(_profileRepo, connectivity: widget.connectivity)..load();
    _homeCubit = HomeCubit(
        HomeRepository(widget.api,
            cache: widget.cache, connectivity: widget.connectivity),
        connectivity: widget.connectivity,
        reminders: SecureReminderStore(),
        tips: HomeTipTurns(widget.store));
    _familyProfilesCubit = FamilyProfilesCubit(
        FamilyProfilesRepository(widget.api,
            cache: widget.cache, connectivity: widget.connectivity),
        connectivity: widget.connectivity)
      ..load();
    // M8: the in-app notification inbox (gap-free — `GET /notifications` was
    // already real; only the Flutter screen was missing). Lives here, not
    // inside `NotificationCenterPage`, so the unread badge on Home's bell and
    // the Layer 1 realtime-poll-to-local-notification bridge both keep
    // working while the patient is on any tab, not only while the inbox
    // screen itself is open.
    unawaited(_sendFirstPhoto());
    _notificationCubit = NotificationCubit(NotificationRepository(widget.api))
      ..load()
      ..startPolling(interval: const Duration(minutes: 1));
    // Re-arm this account's saved reminders once its id is known.
    _reminderStart = _profileCubit.stream
        .map((s) => s.profile?.userId)
        .where((id) => id != null && id.isNotEmpty)
        .take(1)
        .listen((id) {
      // The profile loads after the first frame, so localizations exist.
      if (!mounted) return;
      unawaited(_reminders.start(
          id!, reminderAlertText(AppLocalizations.of(context))));
    });
    _pushService = PushNotificationService(
      repository: _notificationCubit.repo,
      onNotificationReceived: _notificationCubit.load,
    );
    // M8-G-13: sequenced, not two independent `unawaited` calls — Android
    // notification channels must exist before FCM can be told to target one
    // (`android.notification.channel_id`), and a background/terminated push
    // referencing a not-yet-created channel is silently dropped by the OS.
    // Still a single `unawaited` overall, so this never blocks the first
    // frame; `_pushService` itself is still constructed synchronously above
    // since `dispose()` references it unconditionally.
    unawaited(
        _initializeLocalNotifications().then((_) => _pushService.initialize()));
  }

  /// The picture chosen while signing up.
  Future<void> _sendFirstPhoto() async {
    final cubit = _profileCubit;
    final sent = await FirstPhoto.current?.send(ProfileCubit.ownPhotoKey,
        existing: cubit.repo.fetchPhotoBytes,
        upload: (bytes, mimeType) =>
            cubit.repo.uploadPhoto(bytes: bytes, mimeType: mimeType));
    if (sent == true && !cubit.isClosed) await cubit.loadPhoto();
  }

  LocaleController? _channelLanguage;
  void _relabelChannels() {
    final language = _channelLanguage;
    if (language == null) return;
    unawaited(LocalNotificationService.relabelChannels(
        lookupAppLocalizations(language.locale)));
  }

  Future<void> _initializeLocalNotifications() async {
    try {
      await LocalNotificationService.init();
      // Channel names in the phone's settings follow the chosen language.
      if (!mounted) return;
      _channelLanguage = context.read<LocaleController>()
        ..addListener(_relabelChannels);
      _relabelChannels();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Notifications', operation: 'local_init');
    }
  }

  /// Back in the foreground (often from the system "Alarms & reminders"
  /// page): re-arm reminders if their exact-alarm access changed meanwhile.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    final id = _profileCubit.state.profile?.userId;
    if (id == null || id.isEmpty) return;
    unawaited(
        _reminders.resume(id, reminderAlertText(AppLocalizations.of(context))));
  }

  @override
  void dispose() {
    _channelLanguage?.removeListener(_relabelChannels);
    WidgetsBinding.instance.removeObserver(this);
    _profileCubit.close();
    _homeCubit.close();
    _familyProfilesCubit.close();
    // Personal reminder alerts belong to the signed-in account: cancel them
    // when the session ends so a signed-out phone shows nobody's reminders.
    _reminderStart?.cancel();
    unawaited(_reminders.end(_profileCubit.state.profile?.userId));
    _notificationCubit.close();
    unawaited(_pushService.dispose());
    NotificationTaps.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider.value(value: _profileCubit),
        BlocProvider.value(value: _homeCubit),
        BlocProvider.value(value: _familyProfilesCubit),
        BlocProvider.value(value: _notificationCubit),
      ],
      child: BlocBuilder<ProfileCubit, ProfileState>(
        builder: (context, state) {
          if (state.loading && state.profile == null) {
            return const PatientSplash();
          }
          final profile = state.profile;
          if (profile != null && profile.isPlaceholder && !_completionHandled) {
            return ProfileCompletionPage(
              onComplete: () => setState(() => _completionHandled = true),
            );
          }
          return NotificationNavigationHost(
              cubit: _notificationCubit, child: PatientShell(api: widget.api));
        },
      ),
    );
  }
}

class PatientShell extends StatefulWidget {
  const PatientShell({super.key, required this.api});
  final ApiClient api;

  @override
  State<PatientShell> createState() => _PatientShellState();
}

class _PatientShellState extends State<PatientShell> {
  int tab = 0;

  /// A tab is built on its first visit, not at boot: the first screen comes
  /// sooner, and Messages adds no request to the startup traffic.
  final _visited = {0};

  late final _nav = PatientShellNav(
    openServices: () => _selectTab(1),
    openMessages: () => _selectTab(2),
    openProfile: () => _selectTab(3),
    select: _selectTab,
  );

  static const _screens = ['Home', 'Services', 'Messages', 'Profile'];

  /// The number on Messages: the active profile's consultation chats, and the
  /// account holder's own Peer Navigator chats, as that tab lists them.
  late final UnreadChats _unread;
  final _unreadCauses = <StreamSubscription<void>>[];

  void _countUnread() {
    final home = context.read<HomeCubit>().repo;
    final family = context.read<FamilyProfilesCubit>();
    final chats = ChatRepository(home.api, connectivity: home.connectivity);
    final peers =
        PatientPeerRepository(home.api, connectivity: home.connectivity);
    _unread = UnreadChats([
      () => chats.unread(profileId: family.state.activeProfileId),
      () async {
        final active = family.state.activeProfile;
        if (active != null && !active.isSelf) return const {};
        return {
          for (final c in await peers.chats())
            if (c.unread > 0) c.id: (count: c.unread, appointment: null)
        };
      },
    ]);
    var profile = family.state.activeProfileId;
    // Every new message also makes a notice; another profile has other chats.
    _unreadCauses.addAll([
      context
          .read<NotificationCubit>()
          .stream
          .map((s) => s.items
              .where((n) => n.type == 'NEW_CHAT_MESSAGE')
              .map((n) => n.id)
              .firstOrNull)
          .distinct()
          .listen((_) => unawaited(_unread.refresh())),
      family.stream.listen((s) {
        if (s.activeProfileId == profile) return;
        profile = s.activeProfileId;
        unawaited(_unread.forget());
      }),
    ]);
  }

  @override
  void dispose() {
    for (final cause in _unreadCauses) {
      unawaited(cause.cancel());
    }
    _unread.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _countUnread();
    ClientErrorReporter.current?.screen = 'Home';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_makeReady());
      if (!mounted) return;
      final home = context.read<HomeCubit>().repo;
      final profile = context.read<ProfileCubit>();
      unawaited(offerCallAgain(context,
          repo: BookingRepository(home.api, connectivity: home.connectivity),
          familyProfilesCubit: context.read<FamilyProfilesCubit>(),
          myUserId: () => profile.state.profile?.userId));
    });
  }

  /// Gets the other pages ready once Home itself is on screen.
  Future<void> _makeReady() async {
    if (!mounted) return;
    _unread.start();
    // A weak phone keeps its memory free; there each page unpacks its own.
    if (!DeviceSettings.weakPhone.value) {
      await readyArtwork(context,
          folders: const [
            'assets/tiles/',
            'assets/illustrations/',
            'assets/education/',
            'assets/facilities/',
          ],
          dark: Theme.of(context).brightness == Brightness.dark);
    }
    if (!mounted || !SavedContent.keeps) return;
    final home = context.read<HomeCubit>().repo;
    final articles = BlogsRepository(home.api);
    // The smallest first: a short connection is enough for the facilities.
    await FacilityLibrary.refresh(home.api, still: () => mounted);
    final fresh =
        await EducationLibrary.refresh(articles, still: () => mounted);
    if (!mounted) return;
    await prepareFirstPages(home,
        profileId: context.read<FamilyProfilesCubit>().state.activeProfileId,
        still: () => mounted);
    if (fresh) await EducationLibrary.pictures(articles, () => mounted);
  }

  void _selectTab(int index) => setState(() {
        tab = index;
        _visited.add(index);
        ClientErrorReporter.current?.screen = _screens[index];
      });

  /// Android Back on Services, Messages or Profile returns to Home; only Back
  /// on Home leaves the app (D-08c).
  @override
  Widget build(BuildContext context) => PopScope(
        canPop: tab == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _selectTab(0);
        },
        child: _scaffold(context),
      );

  Widget _tab(BuildContext context, int index) => switch (index) {
        0 => PatientHomePage(nav: _nav),
        1 => PatientServicesPage(nav: _nav),
        2 => buildPatientMessagesTab(context, active: tab == 2),
        _ => const PatientProfilePage(),
      };

  Widget _scaffold(BuildContext context) => Scaffold(
        backgroundColor: PatientTokens.bg,
        // The glass nav bar shows the page scrolling under it.
        extendBody: true,
        body: IndexedStack(index: tab, children: [
          for (var i = 0; i < _screens.length; i++)
            if (_visited.contains(i))
              // A hidden tab keeps its place but does no work.
              TickerMode(enabled: i == tab, child: _tab(context, i))
            else
              const SizedBox.shrink(),
        ]),
        bottomNavigationBar: SafeArea(
            top: false,
            child: ValueListenableBuilder(
                valueListenable: _unread,
                builder: (context, _, __) => PatientBottomNav(
                    selected: tab,
                    unread: _unread.total,
                    onSelected: _selectTab))),
      );
}
