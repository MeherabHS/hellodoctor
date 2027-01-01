// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/network/api_client.dart';
import '../../../core/video/call_controller.dart';
import '../booking/join_eligibility.dart';

/// Translates a refused `POST /consultations/:id/rtc-token` into a typed,
/// actionable failure using the backend's stable error `code` (never its human
/// text), distinguishing: too early, window closed, invalid appointment state,
/// session needing review, already live elsewhere, auth, offline and service
/// errors. Deterministic denials are not retryable; offline/5xx are.
///
/// `opensAt` is the server-supplied room-open instant (used only to word a
/// too-early denial in EAT); the Agora engine is never touched on any of these.
CallAuthorizationException mapMintFailure(ApiException e,
    {DateTime? opensAt, DateTime? now}) {
  switch (e.code) {
    case 'NOT_YET_OPEN':
      return CallAuthorizationException('NOT_YET_OPEN',
          joinDenialText('NOT_YET_OPEN', opensAt: opensAt, now: now),
          opensAt: opensAt);
    case 'WINDOW_CLOSED':
    case 'INVALID_STATE':
    case 'NOT_VIDEO':
    case 'NEEDS_REVIEW':
      return CallAuthorizationException(e.code!, joinDenialText(e.code!));
  }
  // Said "already live", without Retry (edge cases 2027-01-01, EC-16).
  if (e.sessionRenewed) {
    return CallAuthorizationException('SESSION_RENEWED', e.userMessage,
        retryable: true);
  }
  if (e.isConflict) {
    return const CallAuthorizationException(
        'ALREADY_LIVE', 'You are already live in another consultation.');
  }
  if (e.status == 401) {
    return const CallAuthorizationException(
        'UNAUTHENTICATED', 'Your session expired. Please sign in again.');
  }
  if (e.status == 403) {
    return const CallAuthorizationException(
        'FORBIDDEN', 'You are not authorized to join this consultation.');
  }
  if (e.status == null || e.status! >= 500) {
    return CallAuthorizationException(
        e.status == null ? 'NETWORK' : 'SERVICE',
        e.status == null
            ? 'Network unavailable. Check your connection and try again.'
            : kNetworkErrorMessage,
        retryable: true);
  }
  return const CallAuthorizationException(
      'DENIED', 'This consultation could not be joined right now.');
}
