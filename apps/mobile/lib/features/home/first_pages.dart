// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/time/server_clock.dart';
import '../../core/cache/first_preparation.dart';
import '../../core/widgets/person_photo.dart';
import '../doctor/articles_repository.dart';
import '../doctor/doctor_repository.dart';
import '../notifications/notification_repository.dart';
import '../peer/peer_repository.dart';
import '../peer/peer_ui.dart' show peerDay;

// Loads what the main pages show, once after installing and signing in
// ([FirstPreparation]). The requests are the pages' own, so each page finds
// exactly what it asks for. Chat messages are left out (loading them tells the
// patient they have arrived), and so is a patient's case history (each look
// at it is recorded, and allowed only around a consultation).

const _photos = 12;

/// The queue, slots, chats and questions are loaded by the shell itself.
Future<void> prepareDoctorPages(DoctorRepository repo,
        {required bool Function() still}) =>
    FirstPreparation.run(still: still, [
      repo.consultationHistory,
      ArticlesRepository(repo.api).list,
      NotificationRepository(repo.api).getPreferences,
      () async {
        for (final a in (repo.savedHistory ?? const []).take(_photos)) {
          if (!still()) return;
          await PersonPhotoCache.load(
              repo.api, appointmentCounterpartPhotoPath(a.id));
        }
      },
    ]);

Future<void> preparePeerPages(PeerRepository repo,
    {required bool Function() still}) {
  final today = peerDay(ServerClock.now());
  return FirstPreparation.run(still: still, [
    repo.requests,
    repo.chats,
    () => repo.slots(today, today.add(const Duration(days: 1))),
    () => repo.questions('OPEN'),
    () => repo.questions('ANSWERED'),
    () => repo.referralDoctorPart('', null, 25, 0),
    () => NotificationRepository(repo.api).list(limit: 50),
    () async {
      final people = {
        for (final c in repo.savedChats ?? const <PeerChatSummary>[])
          c.requestId,
        for (final r in repo.savedRequests ?? const <PeerInboxItem>[]) r.id,
      };
      for (final id in people.take(_photos)) {
        if (!still()) return;
        await PersonPhotoCache.load(
            repo.api, peerRequestCounterpartPhotoPath(id));
      }
    },
  ]);
}
