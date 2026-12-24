// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/cache/first_preparation.dart';
import '../../core/widgets/person_photo.dart';
import '../notifications/notification_repository.dart';
import 'blogs/blogs_models.dart';
import 'blogs/blogs_repository.dart';
import 'booking/booking_repository.dart';
import 'directory/directory_repository.dart';
import 'directory/doctor_photo_avatar.dart';
import 'education/education_topics.dart';
import 'facilities/facility_models.dart';
import 'facilities/facility_repository.dart';
import 'home/home_repository.dart';
import 'peer/peer_repository.dart';
import 'qna/qna_models.dart';
import 'qna/qna_repository.dart';
import 'vault/vault_repository.dart';

/// Loads what the sections opened from Home show, once after installing and
/// signing in ([FirstPreparation]). The requests are the pages' own, so each
/// page finds exactly what it asks for.
///
/// Consultation chats are left out: loading one tells the other side that its
/// messages have arrived.
Future<void> prepareFirstPages(HomeRepository home,
    {required String language,
    required String? profileId,
    required bool Function() still}) {
  final api = home.api;
  final doctors = DirectoryRepository(api,
      cache: home.cache, connectivity: home.connectivity);
  final booking = BookingRepository(api, connectivity: home.connectivity);
  final peers = PatientPeerRepository(api, connectivity: home.connectivity);
  final records =
      VaultRepository(api, cache: home.cache, connectivity: home.connectivity);
  final questions = QnaRepository(api);
  final articles = BlogsRepository(api);
  final facilities = FacilityRepository(api);
  final notices = NotificationRepository(api);

  // Only the photos and covers at the top of a page.
  const top = 12;
  Future<void> covers(BlogPage? page) async {
    final listed = page?.items ?? const <BlogArticleDto>[];
    for (final a in listed.where((a) => a.hasCover).take(4)) {
      if (!still()) return;
      await articles.coverOnce(a.id, a.coverImageId!);
    }
  }

  return FirstPreparation.run(still: still, [
    () => booking.myAppointments('upcoming', profileId: profileId),
    () => booking.myAppointments('past', profileId: profileId),
    // The list only: opening a record tells the clinic that it was seen.
    records.documents,
    doctors.search,
    () => doctors.search(modality: 'VIDEO'),
    () => doctors.search(modality: 'CHAT'),
    peers.peers,
    peers.myRequests,
    peers.chats,
    for (final channel in QnaChannel.values)
      () => questions.feed(channel: channel),
    () => facilities.list(const FacilityFilter()),
    for (final topic in EducationTopic.values)
      () =>
          articles.discover(language: language, limit: 50, topic: topic.apiKey),
    () => articles.discover(language: language, limit: 50, videos: true),
    () => articles.discover(
        language: language, limit: 50, standaloneQuizzes: true),
    notices.list,
    notices.getPreferences,
    // Small photos of people.
    () async {
      for (final d in (doctors.savedDoctors(null) ?? const [])
          .where((d) => d.hasPhoto)
          .take(top)) {
        if (!still()) return;
        await DoctorPhotoAvatar.ready(doctors, d);
      }
    },
    () async {
      for (final c in (peers.savedChats ?? const []).take(top)) {
        if (!still()) return;
        await PersonPhotoCache.load(
            api, peerRequestCounterpartPhotoPath(c.requestId));
      }
    },
    // Article covers and facility photos are larger.
    () async {
      if (!await FirstPreparation.onWifi()) return;
      final listed = facilities.saved(const FacilityFilter())?.items;
      for (final f in (listed ?? const <FacilityDto>[]).take(top)) {
        if (!still()) return;
        if (f.imagePath case final path?) await facilities.photo(path);
      }
      for (final topic in EducationTopic.values) {
        await covers(articles.savedPage(
            language: language, limit: 50, topic: topic.apiKey));
      }
      await covers(
          articles.savedPage(language: language, limit: 50, videos: true));
    },
  ]);
}
