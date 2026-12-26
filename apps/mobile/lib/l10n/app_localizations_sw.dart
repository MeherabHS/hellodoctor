// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Swahili (`sw`).
class AppLocalizationsSw extends AppLocalizations {
  AppLocalizationsSw([String locale = 'sw']) : super(locale);

  @override
  String get batteryPromptTitle => 'Pokea vikumbusho kwa wakati';

  @override
  String get batteryPromptBody =>
      'Simu yako inaweza kusimamisha programu hii chinichini ili kuokoa betri. Hilo linaweza kuchelewesha au kuzuia vikumbusho vya mashauriano na ujumbe. Ili uvipokee kwa wakati, ruhusu programu iendelee kufanya kazi chinichini.';

  @override
  String get batteryPromptLater => 'Si sasa';

  @override
  String get batteryPromptOpenSettings => 'Fungua mipangilio';

  @override
  String get batteryStepsSamsung =>
      'Gusa Fungua mipangilio, kisha Battery, na uchague Unrestricted. Pia hakikisha programu hii haiko kwenye Sleeping apps (Settings > Battery > Background usage limits).';

  @override
  String get batteryStepsTranssion =>
      'Gusa Fungua mipangilio, kisha Battery, na uruhusu programu ifanye kazi chinichini (zima battery optimisation). Kwenye Phone Master, ruhusu programu hii ijiwashe yenyewe (auto-start).';

  @override
  String get batteryStepsXiaomi =>
      'Gusa Fungua mipangilio, kisha Battery saver, na uchague No restrictions. Kisha washa Autostart.';

  @override
  String get batteryStepsOppo =>
      'Gusa Fungua mipangilio, kisha Battery, na uwashe Allow background activity. Pia ruhusu Auto launch.';

  @override
  String get batteryStepsVivo =>
      'Gusa Fungua mipangilio, kisha Battery, na uruhusu matumizi makubwa ya betri chinichini. Pia ruhusu Auto-start.';

  @override
  String get batteryStepsHuawei =>
      'Gusa Fungua mipangilio, kisha Battery, kisha App launch. Weka programu hii kwenye Manage manually na uwashe swichi zote tatu.';

  @override
  String get batteryStepsOther =>
      'Gusa Fungua mipangilio, kisha Battery, na uchague Unrestricted (au Don\'t optimise).';

  @override
  String get chatReceiptSending => 'Inatumwa';

  @override
  String get chatReceiptSent => 'Imetumwa';

  @override
  String get chatReceiptRead => 'Imesomwa';

  @override
  String get notificationsTitle => 'Arifa';

  @override
  String get notificationsSubtitle =>
      'Vikumbusho vya miadi na taarifa muhimu za akaunti.';

  @override
  String get notificationsMarkAllRead => 'Tia alama zote zimesomwa';

  @override
  String get notificationsLoadError =>
      'Arifa hazikuweza kupakiwa. Tafadhali jaribu tena.';

  @override
  String get notificationsRefreshError =>
      'Arifa hazikuweza kusasishwa. Tafadhali jaribu tena.';

  @override
  String get notificationsEmpty => 'Bado hakuna arifa';

  @override
  String get notificationsLoadOlder => 'Pakia arifa za awali';

  @override
  String get notificationsLoadingOlder => 'Inapakia arifa za awali...';

  @override
  String get notificationDestinationError =>
      'Ukurasa huu haupatikani au huna ruhusa tena. Tafadhali jaribu tena kutoka kwenye arifa zako.';

  @override
  String get retryButton => 'Jaribu tena';

  @override
  String get doctorLabel => 'Daktari';

  @override
  String get patientLabel => 'Mgonjwa';

  @override
  String get restoringSession => 'Inarejesha kipindi salama cha daktari...';

  @override
  String get notificationLanguage => 'Lugha ya arifa';

  @override
  String get notificationSettingsError =>
      'Imeshindwa kuhifadhi mipangilio ya arifa.';

  @override
  String get cacheOffline => 'Nje ya mtandao — inaonyesha data iliyohifadhiwa';

  @override
  String cacheLastUpdated(String time) {
    return 'Ilisasishwa $time';
  }

  @override
  String cacheOfflineUpdated(String time) {
    return 'Nje ya mtandao — inaonyesha data iliyohifadhiwa · Ilisasishwa $time';
  }

  @override
  String get settingsTitle => 'Mipangilio ya arifa';

  @override
  String get settingsLoadError => 'Imeshindwa kupakia mipangilio ya arifa.';

  @override
  String get settingsGreetings => 'Salamu';

  @override
  String get settingsGreetingsHelp =>
      'Salamu za asubuhi, siku za kuzaliwa na sikukuu za Kenya';

  @override
  String get settingsReligious => 'Salamu za sikukuu za kidini';

  @override
  String get settingsReligiousHelp =>
      'Salamu za Iddi, Ijumaa Kuu, Pasaka na Krismasi';

  @override
  String get settingsRoutine => 'Taarifa za kawaida';

  @override
  String get settingsRoutineHelp =>
      'Hali ya makala na arifa nyingine za shughuli';

  @override
  String get settingsAnnouncements => 'Vidokezo na taarifa mpya';

  @override
  String get settingsAnnouncementsHelp =>
      'Arifa za hiari kama vidokezo vya afya na makala mpya. Matangazo ya AfyaMkononi hukufikia kila wakati.';

  @override
  String get settingsQuietHours => 'Saa za utulivu';

  @override
  String get settingsQuietHoursHelp =>
      'Subirisha arifa zisizo za dharura katika kipindi hiki. Vikumbusho vya ushauri, matangazo ya AfyaMkononi na arifa za muda maalumu havitacheleweshwa.';

  @override
  String get settingsStartsAt => 'Huanza saa';

  @override
  String get settingsEndsAt => 'Huisha saa';

  @override
  String get notificationsToday => 'Leo';

  @override
  String get notificationsYesterday => 'Jana';

  @override
  String get notificationsEarlier => 'Awali';

  @override
  String get notificationsFilterAll => 'Zote';

  @override
  String get notificationsFilterAppointments => 'Miadi';

  @override
  String get notificationsFilterMessages => 'Ujumbe';

  @override
  String get notificationsFilterSystem => 'Mfumo';

  @override
  String get notificationsJustNow => 'Sasa hivi';

  @override
  String notificationsMinutesAgo(int count) {
    return 'Dakika $count zilizopita';
  }

  @override
  String notificationsHoursAgo(int count) {
    return 'Saa $count zilizopita';
  }

  @override
  String get welcomeStart => 'Anza';

  @override
  String get doctorWelcomeTitle => 'Karibu, Daktari!';

  @override
  String get doctorWelcomeBody =>
      'Huduma ya siri na rafiki kwa vijana. Wahudumie kwa video au gumzo.';

  @override
  String get doctorWelcomeTimes => 'Upatikanaji';

  @override
  String get doctorWelcomeTimesText => 'Weka muda unaopatikana.';

  @override
  String get doctorWelcomeVisits => 'Miadi Yangu';

  @override
  String get doctorWelcomeVisitsText => 'Ona anayefuata na ujiunge naye.';

  @override
  String get doctorWelcomeQuestions => 'Maswali ya Wazi';

  @override
  String get doctorWelcomeQuestionsText => 'Jibu maswali yasiyo na majina.';

  @override
  String get peerWelcomeTitle => 'Karibu, Mwelekezi Rika';

  @override
  String get peerWelcomeBody =>
      'Kuwa mpole, kuwa na heshima, na utunze siri za watu.';

  @override
  String get peerWelcomeTimes => 'Ratiba na Upatikanaji';

  @override
  String get peerWelcomeTimesText => 'Weka muda unaopatikana.';

  @override
  String get peerWelcomeRequests => 'Maombi ya Msaada';

  @override
  String get peerWelcomeRequestsText => 'Kubali au kataa kila ombi.';

  @override
  String get peerWelcomeChats => 'Mazungumzo';

  @override
  String get peerWelcomeChatsText => 'Zungumza na unaowasaidia.';

  @override
  String get brandTagline => 'Kinga · Pima · Tibu · Dumisha Afya';

  @override
  String get batteryPromptAllow => 'Ruhusu';

  @override
  String get deliveryNotificationsOffTitle => 'Arifa zimezimwa';

  @override
  String get deliveryNotificationsOffBody =>
      'Ziwashe ili usikose vikumbusho vya mashauriano na ujumbe.';

  @override
  String get deliveryChannelsOffBody =>
      'Baadhi ya aina za arifa zimezimwa, hivyo unaweza kukosa vikumbusho au ujumbe.';

  @override
  String get deliveryBatteryTitle => 'Vikumbusho vinaweza kuchelewa';

  @override
  String get deliveryBatteryBody =>
      'Uokoaji wa betri unaweza kusimamisha programu hii ikiwa nyuma. Iruhusu iendelee ili vikumbusho vifike kwa wakati.';

  @override
  String get deliveryFix => 'Washa';

  @override
  String get onboardingLanguage => 'Lugha';

  @override
  String get onboardingLanguageEnglish => 'Kiingereza';

  @override
  String get onboardingLanguageSwahili => 'Kiswahili';

  @override
  String get appearanceTitle => 'Mwonekano';

  @override
  String get appearanceSubtitle => 'Otomatiki hufuata simu yako';

  @override
  String get appearanceAlwaysLight => 'Mwanga kila wakati';

  @override
  String get appearanceAlwaysDark => 'Giza kila wakati';

  @override
  String get appearanceAuto => 'Otomatiki';

  @override
  String get appearanceAutoLabel => 'Fuata mpangilio wa simu';

  @override
  String get appearanceLight => 'Mwanga';

  @override
  String get appearanceDark => 'Giza';

  @override
  String get splashRestoring => 'Inarejesha kipindi chako salama…';
}
