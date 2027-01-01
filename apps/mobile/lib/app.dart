// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'features/peer/peer_pages.dart';
import 'features/peer/peer_repository.dart';
import 'features/home/first_pages.dart';
import 'core/widgets/ready_artwork.dart';
import 'core/device/light_mode.dart';
import 'core/notifications/notification_taps.dart';
import 'features/notifications/notification_navigation.dart';
import 'core/l10n/doctor_locale.dart';
import 'core/theme/calm_scroll.dart';
import 'core/theme/care_colors.dart';
import 'core/theme/care_glass.dart';
import 'core/theme/care_theme.dart';
import 'core/widgets/care_splash.dart';
import 'l10n/app_localizations.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'core/network/api_client.dart';
import 'core/media/first_photo.dart';
import 'core/network/app_update_gate.dart';
import 'core/network/chat_live.dart';
import 'core/network/screen_refresh.dart';
import 'core/network/client_error_reporter.dart';
import 'core/notifications/push_notification_service.dart';
import 'core/network/connectivity_service.dart';
import 'core/cache/doctor_cache_store.dart';
import 'core/cache/saved_content.dart';
import 'core/cache/saved_documents.dart';
import 'core/cache/saved_photos.dart';
import 'core/notifications/background_sync_worker.dart';
import 'core/notifications/battery_optimization.dart';
import 'core/notifications/local_notification_service.dart';
import 'core/notifications/unread_chats.dart';
import 'core/theme/tokens.dart';
import 'core/widgets/nav_icons.dart';
import 'core/widgets/pill_bottom_nav.dart';
import 'core/widgets/afya_auth_widgets.dart';
import 'core/widgets/startup_error_page.dart';
import 'features/auth/auth_cubit.dart';
import 'features/auth/forgot_password_page.dart';
import 'features/auth/welcome_pages.dart';
export 'features/auth/doctor_registration_page.dart' show RegistrationPage;
import 'features/doctor/doctor_cubit.dart';
import 'features/doctor/doctor_models.dart';
import 'features/doctor/call_again.dart';
import 'features/doctor/doctor_pages.dart';
import 'features/doctor/doctor_repository.dart';
import 'features/notifications/notification_cubit.dart';
import 'features/notifications/notification_repository.dart';
import 'features/home/consultation_history_tab.dart';
import 'features/home/home_pages.dart';
import 'features/onboarding/account_onboarding_gate.dart';
import 'features/onboarding/doctor_onboarding_page.dart';
import 'core/widgets/motion.dart';

class HelloDoctorApp extends StatefulWidget {
  const HelloDoctorApp({super.key});
  @override
  State<HelloDoctorApp> createState() => _AppState();
}

class _AppState extends State<HelloDoctorApp> with WidgetsBindingObserver {
  SecureTokenStore? secureStore;
  DoctorCacheStore? cache;
  ConnectivityService? connectivity;
  ApiClient? api;
  AuthCubit? auth;
  // Set only if wiring up the services above throws (e.g. a misconfigured
  // backend address). Building a bare widget tree here — rather than letting
  // the exception propagate out of initState — is what keeps a startup
  // failure from rendering as an unexplained blank screen on a real device.
  Object? _startupError;
  DoctorLocaleController? locale;
  CareThemeController? appearance;
  Timer? _incidentRetryTimer;
  StreamSubscription<AuthState>? _authSubscription;
  StreamSubscription<NetworkStatus>? _networkSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initializeServices();
  }

  /// Renews a session that ran out, or is about to, while the app was in the
  /// background, so the first screen does not start with a refused request.
  /// One ended elsewhere (logout, admin action) is noticed by the next
  /// request, which the server refuses. Deliberately lightweight: it is the
  /// same `refreshSession()` the API client already calls on an ordinary
  /// 401, which on genuine failure invokes the already-wired
  /// `onSessionExpired` callback (see `_initializeServices` -> `AuthCubit`)
  /// to sign the doctor out — no new state-transition path is introduced.
  /// Errors are swallowed here because this is a background correctness
  /// check, not a user-initiated action; the resulting `SignedOut` state (if
  /// any) is what actually surfaces to the UI.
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
    _networkSubscription?.cancel();
    auth?.close();
    api?.dispose();
    connectivity?.dispose();
    locale?.dispose();
    appearance?.dispose();
    super.dispose();
  }

  void _initializeServices() {
    ClientErrorReporter.current = null;
    // Dispose anything a previous failed attempt partially constructed
    // before retrying, so a tapped "Try again" can't leak sockets/listeners.
    _incidentRetryTimer?.cancel();
    _authSubscription?.cancel();
    _networkSubscription?.cancel();
    auth?.close();
    api?.dispose();
    connectivity?.dispose();
    try {
      secureStore = SecureTokenStore();
      cache = DoctorCacheStore(secureStore!);
      // Photos and pages opened before: encrypted, small, wiped at sign-out.
      SavedPhotos.configure(secureStore!);
      SavedContent.configure(secureStore!);
      FirstPhoto.current = FirstPhoto(secureStore!);
      SavedDocuments.configure(secureStore!);
      connectivity = ConnectivityService.current = ConnectivityService();
      api = ApiClient(tokenStore: secureStore);
      ClientErrorReporter.current = ClientErrorReporter(api!,
          authenticated: () => auth?.state is SignedIn);
      ClientErrorReporter.current!.loadBuildMetadata();
      locale ??= DoctorLocaleController(secureStore!)..load();
      appearance ??= CareThemeController(secureStore!)..load();
      // An onboarding language choice is saved to the account at once.
      locale!.bindServerSync(
          (code) => NotificationRepository(api!).syncLanguage(code));
      auth = AuthCubit(api!, cache: cache);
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
      _networkSubscription = connectivity!.changes.listen((status) {
        if (status == NetworkStatus.online) {
          unawaited(ClientErrorReporter.current?.flushStartup());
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
  Widget build(BuildContext c) {
    final startupError = _startupError;
    if (startupError != null) {
      return StartupErrorPage(
          error: startupError, onRetry: () => setState(_initializeServices));
    }
    return CareThemeScope(
        controller: appearance!,
        child: DoctorLocaleScope(
            controller: locale!,
            child: ListenableBuilder(
                listenable: Listenable.merge([locale!, appearance!]),
                builder: (context, _) => BlocProvider.value(
                    value: auth!,
                    child:
                        BlocBuilder<AuthCubit, AuthState>(builder: (_, state) {
                      Widget application(Widget home, {bool doctor = false}) =>
                          MaterialApp(
                              key: ValueKey(state is SignedIn),
                              scrollBehavior: const CalmScrollBehavior(),
                              locale: locale!.locale,
                              localizationsDelegates:
                                  AppLocalizations.localizationsDelegates,
                              supportedLocales:
                                  AppLocalizations.supportedLocales,
                              navigatorObservers: [screenRouteObserver],
                              debugShowCheckedModeBanner: false,
                              // Every signed-in Doctor screen sits on the frosted
                              // page with the Kenyan ring (2026-12-24).
                              theme: doctor
                                  ? DoctorTokens.doctorTheme()
                                  : DoctorTokens.theme(),
                              darkTheme: doctor
                                  ? DoctorTokens.doctorDarkTheme()
                                  : DoctorTokens.darkTheme(),
                              // Sign-in and registration stay light; the restoring
                              // splash and the signed-in app follow Appearance.
                              themeMode: careDarkModeEnabled &&
                                      (state is SignedIn ||
                                          state is SessionRestoring)
                                  ? appearance!.mode
                                  : ThemeMode.light,
                              builder: careDarkModeEnabled
                                  ? (context, child) =>
                                      AnnotatedRegion<SystemUiOverlayStyle>(
                                          value: careOverlayStyle(
                                              Theme.of(context).brightness),
                                          child:
                                              child ?? const SizedBox.shrink())
                                  : null,
                              home: home);
                      if (state is SignedIn && state.isPeer) {
                        // Peer Navigators get their own screens; no doctor data.
                        return application(PeerApp(
                            repo: PeerRepository(api!),
                            onboardingStore: secureStore));
                      }
                      if (state is SignedIn) {
                        // Scope both the Navigator and all routed subflows to this account.
                        // Removing these providers on logout also disposes their route
                        // stack and, for NotificationCubit, any in-flight requests.
                        return MultiBlocProvider(
                            providers: [
                              BlocProvider<DoctorCubit>(
                                  create: (_) => DoctorCubit(DoctorRepository(
                                      api!,
                                      cache: cache,
                                      connectivity: connectivity!))),
                              BlocProvider<NotificationCubit>(
                                  create: (_) => NotificationCubit(
                                      NotificationRepository(api!))
                                    ..startPolling(
                                        interval: const Duration(minutes: 1))),
                            ],
                            child: application(
                                doctor: true,
                                Builder(
                                    builder: (context) =>
                                        NotificationNavigationHost(
                                            cubit: context
                                                .read<NotificationCubit>(),
                                            child: DoctorShell(
                                                onboardingStore:
                                                    secureStore)))));
                      }
                      return application(state is SessionRestoring
                          ? const CareSplash()
                          : WelcomePage(auth: auth!));
                    })))));
  }
}

/// Panel 1 of the Doctor reference board. Layout only: every action still
/// goes through the same [AuthCubit] calls as before.
/// How long the code works, then "Send a new code": one counter on the screen
/// (product owner, 2027-01-02). A code whose tries are gone is over at once;
/// then it counts down while the server would refuse another.
class NewCodeButton extends StatefulWidget {
  const NewCodeButton({super.key, required this.auth, required this.busy});
  final AuthCubit auth;
  final bool busy;
  @override
  State<NewCodeButton> createState() => _NewCodeButtonState();
}

class _NewCodeButtonState extends State<NewCodeButton> {
  late final Timer _tick = Timer.periodic(
      const Duration(seconds: 1), (_) => mounted ? setState(() {}) : null);
  @override
  void initState() {
    super.initState();
    _tick.isActive;
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lasts =
        ((widget.auth.codeEnds?.difference(DateTime.now()).inMilliseconds ??
                    0) /
                1000)
            .ceil();
    if (lasts > 0) {
      return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
          child: Text(
              'Code expires in ${waitTime(lasts)}.\nThen you can ask for a new one.',
              key: const ValueKey('code-expires'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: context.care.slate)));
    }
    final left = (widget.auth.newCodeWait.inMilliseconds / 1000).ceil();
    // After the app was closed a new code needs the password again.
    final again = widget.auth.canSendNewCode;
    return TextButton(
        key: const ValueKey('code-send-new'),
        onPressed: widget.busy || left > 0
            ? null
            : again
                ? widget.auth.sendNewCode
                : widget.auth.restartLogin,
        style:
            TextButton.styleFrom(disabledForegroundColor: context.care.slate),
        child: Text(left > 0
            ? 'Send a new code in ${waitTime(left)}'
            : again
                ? 'Send a new code'
                : 'Start again to get a new code'));
  }
}

/// A green line under the code. Gone at [until], when it stops being true.
class _CodeNote extends StatefulWidget {
  const _CodeNote(this.text, {this.until});
  final String text;
  final DateTime? until;
  @override
  State<_CodeNote> createState() => _CodeNoteState();
}

class _CodeNoteState extends State<_CodeNote> {
  Timer? _end;
  bool _over = false;

  @override
  void initState() {
    super.initState();
    final until = widget.until;
    if (until == null) return;
    _end = Timer(
        until.difference(DateTime.now()), () => setState(() => _over = true));
  }

  @override
  void dispose() {
    _end?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _over
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(widget.text,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: context.care.primary)));
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.auth});
  final AuthCubit auth;
  @override
  State<LoginPage> createState() => _LoginState();
}

class _LoginState extends State<LoginPage> {
  late final TextEditingController email;
  final password = TextEditingController(), otp = TextEditingController();
  bool _hidePassword = true;
  @override
  void initState() {
    super.initState();
    email = TextEditingController(text: widget.auth.codeEmail);
  }

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    otp.dispose();
    super.dispose();
  }

  // The password goes as typed: a space can be part of it, and registration,
  // the reset and the website keep it.
  void _signIn() => widget.auth.login(email.text.trim(), password.text);

  @override
  Widget build(BuildContext c) {
    return Scaffold(
        backgroundColor: c.care.screen,
        body: SafeArea(
            child: SingleChildScrollView(
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: Appear(child:
                            BlocBuilder<AuthCubit, AuthState>(builder: (_, s) {
                          final busy = s is AuthBusy;
                          final m = s is MfaRequired ||
                              (busy && widget.auth.inCodeStep);
                          return Column(children: [
                            // Built to
                            // docs/design/afyamkononi-doctor-signin-reference.png;
                            // the scene is cut from that design.
                            if (Navigator.of(context).canPop())
                              Align(
                                  alignment: Alignment.centerLeft,
                                  child: Padding(
                                      padding: const EdgeInsets.only(left: 6),
                                      child: IconButton(
                                          tooltip: 'Back',
                                          onPressed: busy
                                              ? null
                                              : () => Navigator.of(context)
                                                  .maybePop(),
                                          icon: Icon(Icons.arrow_back,
                                              color: c.care.navy))))
                            else
                              const SizedBox(height: 16),
                            const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 72),
                                child: AfyaBrandLockup()),
                            const SizedBox(height: 6),
                            AspectRatio(
                                aspectRatio: 941 / 562,
                                child: Image.asset(
                                    'assets/auth/signin_scene.webp',
                                    fit: BoxFit.cover,
                                    excludeFromSemantics: true)),
                            const SizedBox(height: 14),
                            Text(m ? 'Check your email' : 'Welcome, Team',
                                style: TextStyle(
                                    fontSize: 27,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.3,
                                    color: c.care.navy)),
                            const SizedBox(height: 6),
                            Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 28),
                                child: Text(
                                    m
                                        ? 'Enter the code we emailed you. It can take a minute to arrive.'
                                        : 'Sign in to your professional account',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                        fontSize: 16, color: c.care.slate))),
                            const SizedBox(height: 22),
                            Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 28),
                                child: Column(children: [
                                  if (!m) ...[
                                    AfyaAuthField(
                                        controller: email,
                                        hint: 'Email address',
                                        icon: Icons.mail_outline,
                                        keyboardType:
                                            TextInputType.emailAddress,
                                        autofillHints: const [
                                          AutofillHints.email
                                        ],
                                        textInputAction: TextInputAction.next),
                                    const SizedBox(height: 14),
                                    AfyaAuthField(
                                        controller: password,
                                        hint: 'Password',
                                        icon: Icons.lock_outline,
                                        obscure: _hidePassword,
                                        onToggleObscure: () => setState(() =>
                                            _hidePassword = !_hidePassword),
                                        onSubmitted: (_) {
                                          if (!busy) _signIn();
                                        }),
                                    const SizedBox(height: 24),
                                    AfyaPrimaryButton(
                                        label: 'Sign In',
                                        busy: busy,
                                        onPressed: _signIn),
                                  ] else ...[
                                    AfyaAuthField(
                                        controller: otp,
                                        hint: 'One-time verification code',
                                        icon: Icons.pin_outlined,
                                        keyboardType: TextInputType.number),
                                    const SizedBox(height: 34),
                                    AfyaPrimaryButton(
                                        label: 'Verify and sign in',
                                        busy: busy,
                                        onPressed: () => widget.auth
                                            .verify(otp.text.trim())),
                                  ],
                                  if (s is SignedOut && s.notice != null)
                                    AfyaFormError(s.notice!),
                                  if (s is AuthFailure)
                                    AfyaFormError(s.message,
                                        waitUntil: s.waitUntil,
                                        locked: s.locked),
                                  if (s is MfaRequired && s.error != null)
                                    AfyaFormError(s.error!,
                                        waitUntil: s.waitUntil),
                                  if (s is MfaRequired && s.newCode)
                                    const _CodeNote(
                                        'New code sent. The old one no longer works.'),
                                  if (s is MfaRequired && s.reopened)
                                    _CodeNote(
                                        'We already sent you a code. It still works.',
                                        until: widget.auth.codeEnds),
                                ])),
                            const SizedBox(height: 20),
                            const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 38),
                                child: AfyaSecurityNote(
                                    'Two-factor authentication (2FA) keeps your account secure.')),
                            const SizedBox(height: 10),
                            if (m) NewCodeButton(auth: widget.auth, busy: busy),
                            if (m)
                              TextButton(
                                  onPressed:
                                      busy ? null : widget.auth.restartLogin,
                                  child: const Text('Back to sign in'))
                            else
                              // Registration is reached from the Welcome
                              // screen, so only this link sits here.
                              TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => Navigator.push(
                                          c,
                                          MaterialPageRoute(
                                              builder: (_) =>
                                                  ForgotPasswordPage(
                                                      auth: widget.auth))),
                                  child: const Text('Forgot password?',
                                      style: TextStyle(fontSize: 16))),
                            const SizedBox(height: 16),
                          ]);
                        })))))));
  }
}

/// Panel 12, third phone: shown once the server has accepted a registration.
class RegistrationSubmittedView extends StatelessWidget {
  const RegistrationSubmittedView({super.key, required this.onDone});
  final VoidCallback onDone;
  @override
  Widget build(BuildContext context) => AfyaReviewStatusView(
      title: 'Account Under Review',
      message: 'Your details have been submitted for verification. '
          'We will notify you once your account is approved.',
      steps: const [
        AfyaReviewStep('Profile submitted', done: true),
        AfyaReviewStep('Documents under review', done: true),
        AfyaReviewStep('Approval & activation', done: false),
      ],
      primaryLabel: 'OK',
      onPrimary: onDone);
}

/// Signed-in gate for a doctor whose registration is not verified. Wording
/// follows the server's status; nothing here grants or assumes access.
class VerificationGateView extends StatelessWidget {
  const VerificationGateView(
      {super.key,
      required this.name,
      required this.license,
      required this.status,
      required this.onRefresh,
      required this.onLogout,
      this.reviewNote});
  final String name, license, status;
  final String? reviewNote;
  final VoidCallback onRefresh, onLogout;
  @override
  Widget build(BuildContext context) {
    final details = [name, 'KMPDC Registration: $license'];
    if (status == 'PENDING') {
      return AfyaReviewStatusView(
          title: 'Account Under Review',
          message: 'Your details have been submitted for verification. '
              'We will notify you once your account is approved.',
          details: details,
          steps: const [
            AfyaReviewStep('Profile submitted', done: true),
            AfyaReviewStep('Documents under review', done: true),
            AfyaReviewStep('Approval & activation', done: false),
          ],
          note: reviewNote,
          primaryLabel: 'Refresh status',
          onPrimary: onRefresh,
          secondaryLabel: 'Log out',
          onSecondary: onLogout);
    }
    final (IconData icon, Color color, String title, String message) =
        switch (status) {
      'REJECTED' => (
          Icons.gpp_bad_outlined,
          context.care.danger,
          'Registration Not Approved',
          'Your registration was reviewed and was not approved. '
              'Clinical access is not available.'
        ),
      'REVOKED' => (
          Icons.gpp_bad_outlined,
          context.care.danger,
          'Verification Withdrawn',
          'Your verification has been withdrawn. '
              'Clinical access is not available.'
        ),
      _ => (
          Icons.gpp_maybe_outlined,
          context.care.warning,
          'Verification Unavailable',
          'Your verification status could not be confirmed. '
              'Clinical access requires approval.'
        ),
    };
    return AfyaReviewStatusView(
        icon: icon,
        iconColor: color,
        title: title,
        message: message,
        details: details,
        steps: const [],
        note: reviewNote,
        primaryLabel: 'Refresh status',
        onPrimary: onRefresh,
        secondaryLabel: 'Log out',
        onSecondary: onLogout);
  }
}

class DoctorShell extends StatefulWidget {
  const DoctorShell({super.key, this.onboardingStore});

  /// Where the per-doctor onboarding flag lives; without it (tests, design
  /// previews) the shell shows no onboarding.
  final TokenStore? onboardingStore;

  /// Lets a pushed page (e.g. Settings' Availability tile) switch
  /// the shell back to one of its bottom-nav tabs instead of duplicating
  /// that tab's screen. Looks up the nearest `DoctorShell` ancestor's own
  /// state directly; a no-op if called outside the shell (shouldn't happen
  /// in practice, since every Doctor screen lives under it).
  /// Shows the schedule inside the Appointments tab, keeping the bottom
  /// navigation visible as the schedule design draws it. Callable from a
  /// pushed page as well as from a tab.
  static void openSchedule(BuildContext context) {
    final shell = _ShellState.current;
    if (shell == null) return;
    Navigator.of(shell.context).popUntil((route) => route.isFirst);
    shell.openSchedule();
  }

  /// The tabs, in the order of the bottom bar.
  static const home = 0, appointments = 1, chats = 2, history = 3, more = 4;

  /// Shows one of the tabs, from a tab or from a page on top of them.
  static void switchTab(int index) {
    final shell = _ShellState.current;
    if (shell == null) return;
    Navigator.of(shell.context).popUntil((route) => route.isFirst);
    shell.selectTab(index);
  }

  @override
  State<DoctorShell> createState() => _ShellState();
}

class _ShellState extends State<DoctorShell> with WidgetsBindingObserver {
  static _ShellState? current;
  int tab = 0;
  bool _schedule = false;

  /// The tab the schedule was opened from, for its back arrow.
  int _scheduleFrom = DoctorShell.appointments;

  /// What the History tab last showed; gone with the shell at sign-out.
  final _history = <AppointmentDto>[];

  void openSchedule() => setState(() {
        if (!_schedule) _scheduleFrom = tab;
        tab = DoctorShell.appointments;
        _schedule = true;
        ClientErrorReporter.current?.screen = 'Schedule';
      });
  late final ScreenRefresh _queueRefresh;
  StreamSubscription<NotificationState>? _queueNoticeSubscription;
  Set<String> _knownNotificationIds = {};
  PushNotificationService? _pushService;

  /// The number on Chats, asked at the start and with every new notice: a new
  /// message makes one.
  late final UnreadChats _unread;

  /// Only a verified doctor has chats; the server refuses anyone else.
  void _countUnread() {
    if (!mounted) return;
    if (context.read<DoctorCubit>().state.profile?.verified ?? false) {
      _unread.start();
    }
  }

  void _refreshDoctorData() {
    if (mounted && tab <= 1) unawaited(_queueRefresh.run());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshDoctorData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _queueRefresh.attach(context);
  }

  @override
  void dispose() {
    if (current == this) current = null;
    _unread.dispose();
    _queueRefresh.dispose();
    _queueNoticeSubscription?.cancel();
    unawaited(_pushService?.dispose());
    NotificationTaps.clear();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void selectTab(int index) {
    setState(() {
      tab = index;
      _schedule = false;
      ClientErrorReporter.current?.screen =
          const ['Home', 'Appointments', 'Chats', 'History', 'More'][index];
    });
    if (index <= 1) _refreshDoctorData();
  }

  @override
  void initState() {
    super.initState();
    current = this;
    final doctors = context.read<DoctorCubit>().repo;
    _unread = UnreadChats([doctors.unreadChats]);
    ClientErrorReporter.current?.screen = 'Home';
    final cubit = context.read<DoctorCubit>();
    _queueRefresh = ScreenRefresh(cubit.loadQueue,
        interval: const Duration(seconds: 30),
        enabled: () => tab <= 1,
        hasError: () => cubit.state.error != null,
        networkChanges: cubit.connectivity?.changes);
    final notifications = context.read<NotificationCubit>();
    _knownNotificationIds =
        notifications.state.items.map((item) => item.id).toSet();
    _queueNoticeSubscription = notifications.stream.listen((state) {
      final ids = state.items.map((item) => item.id).toSet();
      final hasNew = ids.difference(_knownNotificationIds).isNotEmpty;
      _knownNotificationIds = ids;
      if (hasNew) {
        _refreshDoctorData();
        _countUnread();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_makeReady(context.read<DoctorCubit>().loadAll()));
      unawaited(_sendFirstPhoto());
      unawaited(offerCallAgain(context));
      unawaited(
          checkDoctorAppUpdate(context, context.read<DoctorCubit>().repo.api));
      context.read<NotificationCubit>().load();
      // M8-G-13: sequenced, not two independent `unawaited` calls — Android
      // notification channels must exist before FCM can be told to target
      // one (`android.notification.channel_id`), and a background/terminated
      // push referencing a not-yet-created channel is silently dropped by
      // the OS. Still a single `unawaited` overall, so this never blocks
      // the first frame.
      unawaited(_initLocalNotificationDelivery()
          .then((_) => _registerDeviceBestEffort()));
    });
  }

  /// The picture chosen while signing up, also while the account is reviewed.
  Future<void> _sendFirstPhoto() async {
    final cubit = context.read<DoctorCubit>();
    final sent = await FirstPhoto.current?.send(DoctorCubit.ownPhotoKey,
        existing: cubit.repo.fetchPhotoBytes,
        upload: (bytes, mimeType) =>
            cubit.repo.uploadPhoto(bytes: bytes, mimeType: mimeType));
    if (sent == true && !cubit.isClosed) await cubit.loadPhoto();
  }

  /// Gets the other pages ready once Home itself is on screen and loaded.
  Future<void> _makeReady(Future<void> home) async {
    unawaited(home.whenComplete(_countUnread));
    // A weak phone keeps its memory free; there each page unpacks its own.
    if (!LightMode.on) {
      await readyArtwork(context,
          folders: const ['assets/tiles/', 'assets/doctor/', 'assets/history/'],
          dark: Theme.of(context).brightness == Brightness.dark);
    }
    await home;
    if (!mounted || !SavedContent.keeps) return;
    final doctor = context.read<DoctorCubit>();
    if (doctor.state.profile?.verified ?? false) {
      await prepareDoctorPages(doctor.repo, still: () => mounted);
    }
  }

  /// Makes the phone ready to show notifications
  /// (see docs/DOCTOR_NOTIFICATION_DELIVERY_ARCHITECTURE.md).
  /// Layer 1 (realtime poll) is already running — `NotificationCubit.
  /// startPolling()` is called right at construction in `app.dart`.
  ///
  /// Each step is independently best-effort: a denied permission never
  /// blocks the shell (spec §18 — "no crash... explain in Settings").
  Future<void> _initLocalNotificationDelivery() async {
    final doctors = context.read<DoctorCubit>();
    try {
      await LocalNotificationService.init();
      unawaited(cancelBackgroundSync());
      // Not on top of a first-login onboarding: wait until it is done.
      if (widget.onboardingStore != null) {
        await notificationSetupMayStart(doctors);
      }
      // Notification permission, then the battery exemption, each after a
      // short explanation (2026-11-20); re-asked on a later launch.
      if (mounted) {
        await BatteryOptimization.ensureReady(context,
            requestPermission: LocalNotificationService.requestPermission);
      }
    } catch (_) {
      // Best-effort — never block the shell or surface an error for this.
    }
  }

  /// Best-effort device-token registration — fire-and-forget telemetry, not
  /// critical path, so any failure (offline, backend hiccup) is swallowed
  /// rather than surfaced to the doctor. See
  /// `NotificationRepository.registerDevice`'s doc comment: the backend push
  /// transport is a confirmed no-op stub today, so this only records a
  /// registration row for whenever a real push provider is wired up.
  Future<void> _registerDeviceBestEffort() async {
    try {
      final cubit = context.read<NotificationCubit>();
      _pushService ??= PushNotificationService(
        repository: cubit.repo,
        onNotificationReceived: cubit.load,
      );
      await _pushService!.initialize();
      if (mounted) {
        final controller = DoctorLocaleScope.maybeOf(context);
        // Let a language just chosen on onboarding reach the server first.
        await controller?.serverSync;
        final revision = controller?.revision;
        final preferences = await cubit.repo.getPreferences();
        if (mounted) {
          await DoctorLocaleScope.maybeOf(context)?.setLanguage(
              preferences.preferredLanguage,
              expectedRevision: revision);
        }
      }
    } catch (_) {
      // Best-effort: never block the shell or surface an error for this.
    }
  }

  @override
  Widget build(BuildContext c) {
    final doctor = c.watch<DoctorCubit>().state;
    final professional = doctor.profile;
    if (professional != null && !professional.verified) {
      return Scaffold(
          backgroundColor: c.care.screen,
          body: VerificationGateView(
              name: professional.name,
              license: professional.license,
              status: professional.verificationStatus,
              reviewNote: professional.reviewNote,
              onRefresh: c.read<DoctorCubit>().loadAll,
              onLogout: c.read<AuthCubit>().logout));
    }
    // Home and Appointments show live appointment data; both are refreshed
    // by the shell. Prescriptions, Q&A and articles are reached from More
    // (product-owner decision, 2026-11-13); chats have their own tab, as in
    // the Patient and Peer Navigator apps (2026-12-26).
    final pages = [
      HomePage(onOpenTab: selectTab),
      _schedule
          ? SchedulePage(
              header: DoctorTopBar(onBack: () => selectTab(_scheduleFrom)))
          : AppointmentsPage(
              onBack: () => selectTab(0), onOpenSchedule: openSchedule),
      const ChatPage(),
      ConsultationHistoryTab(
          kept: _history,
          onBack: () => selectTab(0),
          onOpenAppointments: () => selectTab(DoctorShell.appointments)),
      MorePage(onBack: () => selectTab(0)),
    ];
    final shell = Scaffold(
        // The glass nav bar shows the page scrolling under it.
        extendBody: true,
        body: pages[tab],
        bottomNavigationBar: SafeArea(
            top: false,
            child: ValueListenableBuilder(
                valueListenable: _unread,
                builder: (context, _, __) => DoctorBottomNav(
                    selected: tab,
                    unread: _unread.total,
                    onSelected: selectTab))));
    final store = widget.onboardingStore;
    if (store == null) return shell;
    // Once per approved doctor account on this phone (product-owner
    // instruction, 2026-11-20).
    final account = professional == null
        ? null
        : (professional.userId?.isNotEmpty ?? false)
            ? professional.userId
            : professional.license;
    return DoctorOnboardingGate(
        store: store,
        account: account,
        loading: professional == null && doctor.error == null,
        child: shell);
  }
}

class DoctorBottomNav extends StatelessWidget {
  const DoctorBottomNav(
      {super.key,
      required this.selected,
      required this.onSelected,
      this.unread = 0});
  final int selected;
  final ValueChanged<int> onSelected;

  /// Patients' messages waiting to be read, on Chats.
  final int unread;
  @override
  Widget build(BuildContext context) => PillBottomNav(
          items: [
            const PillNavItem(NavIcon.home, 'Home'),
            const PillNavItem(NavIcon.appointments, 'Appointments'),
            PillNavItem(NavIcon.chats, 'Chats', unread: unread),
            const PillNavItem(NavIcon.history, 'History'),
            const PillNavItem(NavIcon.more, 'More'),
          ],
          selected: selected,
          onSelected: onSelected,
          activeColor: context.glass.selectedText,
          activeFill: context.glass.selected,
          inactiveColor: context.glass.text);
}

/// When the Care app may ask for notification permission and register for
/// push: once a first-login onboarding is out of the way, or as soon as the
/// account shows as still under review. That onboarding only shows for
/// approved accounts, so a doctor under review waited forever and never
/// registered, missing even the approval notice (bug audit Care M6).
@visibleForTesting
Future<void> notificationSetupMayStart(DoctorCubit cubit) {
  bool underReview(DoctorState s) => s.profile != null && !s.profile!.verified;
  if (underReview(cubit.state)) return Future<void>.value();
  return Future.any([
    AccountOnboardingGate.whenHidden(),
    cubit.stream.firstWhere(underReview).then((_) {}),
  ]);
}
