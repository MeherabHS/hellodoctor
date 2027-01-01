// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/theme/care_colors.dart';
import '../../core/theme/care_glass.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'dart:math';
import 'dart:typed_data';
import 'call_files.dart';
import 'clinical_image_viewer.dart';
import 'clinical_pdf_viewer.dart';
import 'clinical_message_bubble.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:permission_handler/permission_handler.dart'
    show openAppSettings;
import '../../core/media/camera_return.dart';
import '../../core/network/api_client.dart';
import '../../core/network/chat_live.dart';
import '../../core/network/keep_fresh.dart';
import '../../core/network/screen_refresh.dart';
import '../../core/theme/tokens.dart';
import '../../core/time/kenya_time.dart';
import '../../core/time/server_clock.dart';
import '../../core/widgets/afya_auth_widgets.dart' show AfyaSecurityNote;
import '../../core/widgets/chat_scroll.dart';
import '../../core/widgets/doctor_widgets.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/hold_to_confirm.dart';
import '../../core/widgets/kenyan_ring.dart';
import '../../core/widgets/motion.dart';
import '../../core/widgets/person_photo.dart';
import '../../core/widgets/unread_badge.dart';
import '../../core/notifications/unread_chats.dart';
import '../auth/auth_cubit.dart';
import 'profile_photo_avatar.dart';
import '../notifications/notification_center_page.dart';
import '../notifications/notification_cubit.dart';
import 'doctor_cubit.dart';
import 'doctor_models.dart';
import 'doctor_repository.dart';
import 'agora_page.dart';
import 'articles_page.dart';
import '../../core/video/call_screen_guard.dart';
import '../peer/peer_ui.dart' show PeerAvatar, PeerHeader, peerListTime;
import '../../core/widgets/photo_review.dart';
import '../../core/validation/person_name.dart';

part 'doctor_pages_queue.dart';
part 'doctor_pages_schedule.dart';
part 'doctor_pages_chat.dart';
part 'doctor_pages_rx.dart';
part 'doctor_pages_qna.dart';
part 'doctor_pages_consultation.dart';
part 'doctor_pages_case_history.dart';
part 'doctor_pages_profile.dart';

/// Shared across every "join/rejoin a live video consultation" entry point
/// in this file — see [CallScreenGuard]'s own doc comment for why one
/// instance, not one per call site.
final _callScreenGuard = CallScreenGuard();

/// Opens the video call for [appointmentId] through the same single guard as
/// every other entry point in this file, for screens that live elsewhere.
void openConsultationCall(BuildContext context, String appointmentId,
        {bool closeOutOnExit = false}) =>
    _callScreenGuard.push(
        context,
        (_) => AgoraPage(
            appointmentId: appointmentId, closeOutOnExit: closeOutOnExit));

/// Shared bell builder so every tab constructs the same `onTap` navigation
/// and reads the same live `NotificationCubit` unread count, without
/// duplicating that wiring five times.
List<Widget> _notificationBellActions(BuildContext context) => [
      NotificationBellAction(
          unreadCount: context.watch<NotificationCubit>().state.unreadCount,
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const NotificationCenterPage())))
    ];

void showError(BuildContext c, Object e, {String? conflict}) {
  final text = e is ApiException && e.isConflict && conflict != null
      ? conflict
      : e is ApiException
          ? e.userMessage
          : 'The request could not be completed.';
  ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(text)));
}

void showMessage(BuildContext c, String text) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(text)));
