// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get batteryPromptTitle => 'Get reminders on time';

  @override
  String get batteryPromptBody =>
      'Your phone may stop this app in the background to save battery. That can delay or block consultation reminders and messages. To get them on time, allow the app to run in the background.';

  @override
  String get batteryPromptLater => 'Not now';

  @override
  String get batteryPromptOpenSettings => 'Open settings';

  @override
  String get batteryStepsSamsung =>
      'Tap Open settings, then Battery, and choose Unrestricted. Also check that this app is not under Sleeping apps (Settings > Battery > Background usage limits).';

  @override
  String get batteryStepsTranssion =>
      'Tap Open settings, then Battery, and allow background running (turn battery optimisation off). In Phone Master, allow this app to auto-start.';

  @override
  String get batteryStepsXiaomi =>
      'Tap Open settings, then Battery saver, and choose No restrictions. Then turn on Autostart.';

  @override
  String get batteryStepsOppo =>
      'Tap Open settings, then Battery, and turn on Allow background activity. Also allow Auto launch.';

  @override
  String get batteryStepsVivo =>
      'Tap Open settings, then Battery, and allow high background power consumption. Also allow Auto-start.';

  @override
  String get batteryStepsHuawei =>
      'Tap Open settings, then Battery, then App launch. Set this app to Manage manually and turn on all three switches.';

  @override
  String get batteryStepsOther =>
      'Tap Open settings, then Battery, and choose Unrestricted (or Don\'t optimise).';

  @override
  String get chatReceiptSending => 'Sending';

  @override
  String get chatReceiptSent => 'Sent';

  @override
  String get chatReceiptRead => 'Read';

  @override
  String get notificationsTitle => 'Notifications';

  @override
  String get notificationsSubtitle => 'Account & activity updates';

  @override
  String get notificationsMarkAllRead => 'Mark all read';

  @override
  String get notificationsLoadError =>
      'Notifications could not be loaded. Please retry.';

  @override
  String get notificationsRefreshError =>
      'Notifications could not be refreshed. Please retry.';

  @override
  String get notificationsEmpty => 'No notifications yet';

  @override
  String get notificationsLoadOlder => 'Load earlier notifications';

  @override
  String get notificationsLoadingOlder => 'Loading earlier notifications...';

  @override
  String get notificationDestinationError =>
      'This destination is unavailable or you no longer have access. Please try again from your inbox.';

  @override
  String get retryButton => 'Retry';

  @override
  String get doctorLabel => 'Doctor';

  @override
  String get patientLabel => 'Patient';

  @override
  String get restoringSession => 'Restoring secure Doctor session...';

  @override
  String get notificationLanguage => 'Notification language';

  @override
  String get notificationSettingsError =>
      'Could not save notification settings.';

  @override
  String get cacheOffline => 'Offline — showing saved data';

  @override
  String cacheLastUpdated(String time) {
    return 'Last updated $time';
  }

  @override
  String cacheOfflineUpdated(String time) {
    return 'Offline — showing saved data · Last updated $time';
  }

  @override
  String get settingsTitle => 'Notification settings';

  @override
  String get settingsLoadError => 'Unable to load notification settings.';

  @override
  String get settingsGreetings => 'Greetings';

  @override
  String get settingsGreetingsHelp =>
      'Good-morning, birthday and Kenyan holiday messages';

  @override
  String get settingsReligious => 'Religious holiday greetings';

  @override
  String get settingsReligiousHelp =>
      'Eid, Good Friday, Easter and Christmas messages';

  @override
  String get settingsRoutine => 'Routine updates';

  @override
  String get settingsRoutineHelp =>
      'Article status and other operational notices';

  @override
  String get settingsAnnouncements => 'Tips and updates';

  @override
  String get settingsAnnouncementsHelp =>
      'Optional notices such as health tips and new articles. Announcements from AfyaMkononi always reach you.';

  @override
  String get settingsQuietHours => 'Quiet hours';

  @override
  String get settingsQuietHoursHelp =>
      'Hold non-urgent notifications during this window. Consultation reminders, AfyaMkononi announcements and time-sensitive alerts are never delayed.';

  @override
  String get settingsStartsAt => 'Starts at';

  @override
  String get settingsEndsAt => 'Ends at';

  @override
  String get notificationsToday => 'Today';

  @override
  String get notificationsYesterday => 'Yesterday';

  @override
  String get notificationsEarlier => 'Earlier';

  @override
  String get notificationsFilterAll => 'All';

  @override
  String get notificationsFilterAppointments => 'Visits';

  @override
  String get notificationsFilterMessages => 'Messages';

  @override
  String get notificationsFilterSystem => 'System';

  @override
  String get notificationsJustNow => 'Just now';

  @override
  String notificationsMinutesAgo(int count) {
    return '$count min ago';
  }

  @override
  String notificationsHoursAgo(int count) {
    return '$count h ago';
  }

  @override
  String get welcomeStart => 'Get Started';

  @override
  String get doctorWelcomeTitle => 'Welcome, Doctor!';

  @override
  String get doctorWelcomeBody =>
      'Confidential, youth-friendly care. Meet your patients by video or chat.';

  @override
  String get doctorWelcomeTimes => 'Availability';

  @override
  String get doctorWelcomeTimesText => 'Set the times you are free.';

  @override
  String get doctorWelcomeVisits => 'My Appointments';

  @override
  String get doctorWelcomeVisitsText => 'See who is next and join them.';

  @override
  String get doctorWelcomeQuestions => 'Open questions';

  @override
  String get doctorWelcomeQuestionsText => 'Answer anonymous questions.';

  @override
  String get peerWelcomeTitle => 'Welcome, Peer Navigator';

  @override
  String get peerWelcomeBody =>
      'Be kind, be respectful, and keep what people tell you private.';

  @override
  String get peerWelcomeTimes => 'Schedule & Availability';

  @override
  String get peerWelcomeTimesText => 'Set the times you are free.';

  @override
  String get peerWelcomeRequests => 'Support Requests';

  @override
  String get peerWelcomeRequestsText => 'Accept or decline each request.';

  @override
  String get peerWelcomeChats => 'Chats';

  @override
  String get peerWelcomeChatsText => 'Talk with the people you support.';

  @override
  String get brandTagline => 'Prevent · Test · Treat · Stay Healthy';

  @override
  String get batteryPromptAllow => 'Allow';

  @override
  String get deliveryNotificationsOffTitle => 'Notifications are off';

  @override
  String get deliveryNotificationsOffBody =>
      'Turn them on so you don\'t miss consultation reminders and messages.';

  @override
  String get deliveryChannelsOffBody =>
      'Some notification types are switched off, so you may miss reminders or messages.';

  @override
  String get deliveryBatteryTitle => 'Reminders may be delayed';

  @override
  String get deliveryBatteryBody =>
      'Battery saving can stop this app in the background. Allow it to run so reminders arrive on time.';

  @override
  String get deliveryFix => 'Turn on';

  @override
  String get onboardingLanguage => 'Language';

  @override
  String get onboardingLanguageEnglish => 'English';

  @override
  String get onboardingLanguageSwahili => 'Kiswahili';

  @override
  String get appearanceTitle => 'Appearance';

  @override
  String get appearanceSubtitle => 'Auto follows your phone';

  @override
  String get appearanceAlwaysLight => 'Always light';

  @override
  String get appearanceAlwaysDark => 'Always dark';

  @override
  String get appearanceAuto => 'Auto';

  @override
  String get appearanceAutoLabel => 'Follow phone setting';

  @override
  String get appearanceLight => 'Light';

  @override
  String get appearanceDark => 'Dark';

  @override
  String get splashRestoring => 'Restoring your secure session…';
}
