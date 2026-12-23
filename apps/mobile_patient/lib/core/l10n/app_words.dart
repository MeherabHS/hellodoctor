// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../l10n/app_localizations.dart';

/// The app's words for code that has no BuildContext (cubits, repositories),
/// in the chosen language. Wired once in lib/app.dart; null (tests, very
/// early start-up) keeps the English given at the call site (bug audit
/// B10/#14: those fallbacks were English only).
AppLocalizations? Function()? currentWords;

/// [pick] from the current language, else [english].
String say(String Function(AppLocalizations t) pick, String english) {
  final words = currentWords?.call();
  return words == null ? english : pick(words);
}
