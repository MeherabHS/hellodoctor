// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:workmanager/workmanager.dart';

/// Until 2026-12-28 the app asked Android to look for new notifications every
/// 15 minutes. That check never reached the server in a release build: every
/// request is signed by a key that only the open app can use, and renewing the
/// session from a second place could end it. Push brings the notifications.
/// What is left here takes the check off phones that still have it.
const String backgroundSyncUniqueName = 'hellodoctor_doctor_background_sync_v1';

/// Best effort: on a phone that never had the check there is nothing to do.
Future<void> cancelBackgroundSync() async {
  try {
    await Workmanager().cancelByUniqueName(backgroundSyncUniqueName);
  } catch (_) {}
}

/// Android still calls this by name until [cancelBackgroundSync] has run.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((_, __) async {
    await cancelBackgroundSync();
    return true;
  });
}
