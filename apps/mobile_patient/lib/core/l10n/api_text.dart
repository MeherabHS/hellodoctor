// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../l10n/app_localizations.dart';
import '../network/api_client.dart';

/// [ApiException.userMessage]'s own words in the patient's language (bug
/// audit B9/B10). Wired once in lib/app.dart.
String apiText(AppLocalizations t, ApiText text) => switch (text) {
      ApiText.serverError => t.authErrServer,
      ApiText.sessionExpired => t.callSessionExpired,
      ApiText.forbidden => t.apiForbidden,
      ApiText.notFound => t.apiNotFound,
      ApiText.conflict => t.apiConflict,
      ApiText.fileTooLarge => t.apiFileTooLarge,
      ApiText.checkInput => t.apiCheckInput,
      ApiText.tooManyAttempts => t.apiTooManyAttempts,
      ApiText.unreachable => t.apiUnreachable,
      ApiText.timedOut => t.apiTimedOut,
      ApiText.offline => t.apiOffline,
      ApiText.cancelled => t.apiCancelled,
      ApiText.sessionRenewed => t.apiSessionRenewed,
      ApiText.needsInternet => t.apiNeedsInternet,
      ApiText.uploadNotReceived => t.apiUploadNotReceived,
    };
