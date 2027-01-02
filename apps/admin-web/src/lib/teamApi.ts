// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {request} from './api';
import type {AdminTitle} from './adminTitle';

/** What an Admin may do (backend domain::models::AdminLevel). */
export type AdminLevel = 'FOUNDING' | 'CONTENT';

/** Admin Team (backend admin_team_handlers.rs). */
export interface TeamAdmin { id: string; level: AdminLevel; /** Both absent from older backends. */ full_name?: string | null; title?: AdminTitle | null; email: string | null; phone: string; is_active: boolean; created_at: string; is_you: boolean; /** Email of the Admin whose invitation this account accepted; null for founding Admins. */ invited_by: string | null; invited_at: string | null }
export type InvitationStatus = 'PENDING' | 'ACCEPTED' | 'REVOKED' | 'EXPIRED';
export interface TeamInvitation { id: string; level: AdminLevel; email: string; invited_by: string | null; created_at: string; expires_at: string; accepted_at: string | null; revoked_at: string | null; status: InvitationStatus }
export interface CreatedInvitation { invitation: {id: string; email: string; expires_at: string}; email_sent: boolean; /** Development only. */ dev_invite_url: string | null }

export const getTeam = () => request<{admins: TeamAdmin[]; invitations: TeamInvitation[]}>('/admin/team');
/** Inviting and resending need the signed-in Admin's current password (sent only in the POST body). */
export const inviteAdmin = (email: string, level: AdminLevel, currentPassword: string) => request<CreatedInvitation>('/admin/team/invitations', {method: 'POST', body: JSON.stringify({email, level, current_password: currentPassword})});
export const resendInvitation = (id: string, currentPassword: string) => request<CreatedInvitation>(`/admin/team/invitations/${encodeURIComponent(id)}/resend`, {method: 'POST', body: JSON.stringify({current_password: currentPassword})});
export const revokeInvitation = (id: string) => request<unknown>(`/admin/team/invitations/${encodeURIComponent(id)}/revoke`, {method: 'POST', body: '{}'});

/** Switches the account of an Admin or a Patient off or on (backend account_access_handlers.rs); `id` is the account's, not the profile's. */
export const setAccountAccess = (id: string, on: boolean, reason: string, currentPassword: string) => request<{id: string; is_active: boolean; open_bookings_count: number}>(`/admin/accounts/${encodeURIComponent(id)}/${on ? 'reactivate' : 'deactivate'}`, {method: 'POST', body: JSON.stringify({reason, current_password: currentPassword})});

export {isPlainEmail} from './inviteEmail';
