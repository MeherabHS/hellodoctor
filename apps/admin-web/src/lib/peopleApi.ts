// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {request, type DataRightsOutcome} from './api';

/** The new name of a checked Doctor or Peer Navigator that waits for an Admin (backend name_change_handlers.rs). */
export interface WaitingName {
  id: string;
  role: 'DOCTOR' | 'PEER';
  /** The doctor's or Peer Navigator's own id. */
  profile_id: string | null;
  old_name: string;
  new_name: string;
  created_at: string;
}
export const listNameChanges = () => request<WaitingName[]>('/admin/name-changes');
/** The person reads `reason` when the old name stays. */
export const decideNameChange = (id: string, accept: boolean, reason = '') =>
  request<{approved: boolean}>(`/admin/name-changes/${encodeURIComponent(id)}/decide`, {method: 'POST', body: JSON.stringify({decision: accept ? 'APPROVE' : 'REJECT', note: reason})});

/** Only for a booking that cannot take place (backend trace_handlers::cancel); the patient is told. */
export const cancelBooking = (appointmentId: string, reason: string) =>
  request<unknown>(`/admin/appointments/${encodeURIComponent(appointmentId)}/cancel`, {method: 'POST', body: JSON.stringify({reason})});

/** Cancels a support session one of the two can no longer attend; refused while both still can. */
export const cancelPeerSession = (requestId: string, reason: string) =>
  request<unknown>(`/admin/peer-sessions/${encodeURIComponent(requestId)}/cancel`, {method: 'POST', body: JSON.stringify({reason})});

/** Deletes a Peer Navigator's account; the profile stays without the person. */
export const executePeerDataRights = (id: string, reason: string) =>
  request<DataRightsOutcome>(`/admin/peers/${encodeURIComponent(id)}/data-rights/erase`, {method: 'POST', body: JSON.stringify({reason})});
