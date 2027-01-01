// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Current Rust DTO fields; no financial or authorization decisions are made here.
import { joinGate, lockedMessage, type JoinInfo } from './join-window.ts';
import { serverNow } from './server-clock.ts';
export type { JoinInfo } from './join-window.ts';
export type RecordDto = Record<string, unknown>;
export interface Profile { id: string; user_id: string; full_name: string; license_number: string; license_authority: string; current_hospital: string; primary_specialty: string; is_verified: boolean; professional_verification_status: 'PENDING' | 'VERIFIED' | 'REJECTED' | 'REVOKED'; license_country: string; professional_verification_note?: string | null; qualifications: string[]; /** The new name of a verified doctor, while an Admin compares it with the KMPDC register. */ pending_name?: string | null }
/** Whether the name just typed now waits for that check, rather than being saved. */
export const nameWaits = (profile: Pick<Profile, 'full_name' | 'pending_name'>, typed: string) => !!profile.pending_name && typed.trim() !== profile.full_name;
export interface Appointment { /** Server-derived join eligibility (authoritative policy). */ join?: JoinInfo; queue_actionable?: boolean; id: string; appointment_number: string; patient_id: string; patient_display_name: string; /** Doctor Web redesign: from the RLS-visible patient row, null when not visible. */ patient_age?: number | null; patient_sex?: string | null; modality: string; status: string; doctor_lifecycle: string; start_time: string; end_time: string; history_access_from: string; history_access_until: string | null; history_access_active: boolean; clinical_outcome: string | null; completed_at?: string | null; /** Recorded by the server when the joining window closed and the consultation never took place; the status stays CONFIRMED. */ missed_at?: string | null; /** The server's prescription decision. */ rx?: RxEligibility | null; conversation_id?: string | null; chat_expires_at?: string | null; chat_locked?: boolean | null }
export interface Slot { bookable?: boolean; id: string; status: string; start_time: string; end_time: string; appointment_id: string | null; patient_display_name: string | null }
export interface Conversation { id: string; appointment_id: string; patient_display_name: string; expires_at: string; is_locked: boolean; last_message_at: string | null; modality?: string; appointment_status?: string }
export interface Message { id: string; sender_id: string; content: string; sent_at: string; attachment_id?: string; attachment?: {id:string;display_name:string;mime_type:string;size_bytes:number}|null }
export interface Question { id: string; question_text: string; status: string; category: string | null; created_at: string; answer_text: string | null; answering_doctor: string | null }
/** `POST /consultations/:id/rtc-token` response (`consultation_handlers::mint_agora_token`) — identical shape for Doctor and Patient callers; role is derived server-side from the authenticated session, never sent here. */
export interface RtcTokenData { app_id: string; channel_name: string; token: string; uid: number; expires_in: number }
export interface DoctorNotification { metadata?:{appointment_id?:string}; id:string; notification_type:string; title:string; body:string; related_entity_type:string|null; related_entity_id:string|null; created_at:string; read_at:string|null }
export interface RxPage { key: string; file: File; preview: string; state: 'LOCAL' | 'UPLOADING' | 'UPLOADED' | 'FAILED'; requestKey: string; documentId?: string; error?: string; uploadNotes?: string; originalBytes?: number; uploadProgress?: number | null;
  /** What the server already had before this page was first sent; absent when it could not be asked. */
  storedBefore?: string[];
  /** It left this computer and no clear answer came back, so the server may have it. */
  unsure?: boolean }

export function messageSide(message: Pick<Message,'sender_id'>, authenticatedUserId: string): 'doctor'|'patient' {
  return message.sender_id === authenticatedUserId ? 'doctor' : 'patient';
}
export function upcomingFirst(appointments: Appointment[]): Appointment[] {
  const serverOrdered = appointments.every(a => typeof a.queue_actionable === 'boolean');
  if (serverOrdered) return [...appointments];
  const terminal = (a: Appointment) => ['COMPLETED', 'CANCELLED', 'EXPIRED', 'PREMATURE_TERMINATION', 'DISPUTED'].includes(a.status) || a.doctor_lifecycle === 'DONE';
  return [...appointments].sort((a, b) => Number(terminal(a)) - Number(terminal(b)) || (terminal(a) ? Date.parse(b.start_time) - Date.parse(a.start_time) : Date.parse(a.start_time) - Date.parse(b.start_time)) || a.id.localeCompare(b.id));
}
type ActionInput = Pick<Appointment,'modality'|'status'|'chat_expires_at'|'chat_locked'> & {queue_actionable?:boolean; join?:JoinInfo};
/** Which consultation mode this appointment is in *intent* — ignores the join
 * window. Used for actions that must stay available regardless of whether the
 * room is currently joinable (e.g. writing a prescription, completing). */
export function consultationIntent(a: ActionInput, now=Date.now()): 'chat'|'call'|null {
  if (a.queue_actionable===false || !['CONFIRMED','WAITING','IN_CONSULTATION'].includes(a.status)) return null;
  if (a.modality==='VIDEO' && a.status==='WAITING') return null;
  if (a.modality==='CHAT' && (a.chat_locked || (a.chat_expires_at && Date.parse(a.chat_expires_at)<=now))) return null;
  return a.modality === 'CHAT' ? 'chat' : a.modality === 'VIDEO' ? 'call' : null;
}
/** Prescription rule (product owner, 2026-11-24; the server enforces the same
 * in prescription_service::doctor_rx_allowed). A doctor prescribes only once
 * the consultation has started — a video call someone has joined
 * (IN_CONSULTATION) or a chat whose window has opened (chats stay CONFIRMED
 * until completed) — or within 24 hours after it was completed while no
 * prescription decision is recorded. Never before; once decided, never again. */
/** The server's prescription decision (`rx` on the doctor queue,
 * prescription_service::doctor_rx_decision). The screens display it instead
 * of re-deriving the rule; the local rule below is only for an older backend. */
export interface RxEligibility { allowed: boolean; reason: string; message?: string; closes_at?: string | null }
type RxInput = Pick<Appointment,'modality'|'status'|'start_time'|'end_time'|'clinical_outcome'> & {completed_at?:string|null; join?:JoinInfo; rx?:RxEligibility|null};
const RX_WINDOW_MS = 24 * 60 * 60 * 1000;
const decided = (a: RxInput) => a.status === 'COMPLETED' && ['COMPLETED_WITH_RX', 'COMPLETED_NO_RX'].includes(a.clinical_outcome ?? '');
/** The consultation has started: a video call both apps joined (or
 * IN_CONSULTATION), or a chat in which both doctor and patient have written. */
export function rxConsultationStarted(a: RxInput, now = serverNow()): boolean {
  if (a.rx) return a.status !== 'COMPLETED' && a.rx.allowed;
  if (a.status === 'IN_CONSULTATION') return true;
  if (a.modality !== 'CHAT' || !['CONFIRMED', 'WAITING'].includes(a.status)) return false;
  const opens = Date.parse(a.join?.join_open_at ?? '') || Date.parse(a.start_time) - 15 * 60 * 1000;
  return Number.isFinite(opens) && now >= opens;
}
/** When a completed consultation's 24-hour window closes (server deadline). */
export function rxClosesAt(a: RxInput): number | null {
  const server = Date.parse(a.rx?.closes_at ?? '');
  if (Number.isFinite(server)) return server;
  const ended = Date.parse(a.completed_at ?? '') || Date.parse(a.end_time);
  return Number.isFinite(ended) ? ended + RX_WINDOW_MS : null;
}
export function rxWindowOpen(a: RxInput, now = serverNow()): boolean {
  if (a.status !== 'COMPLETED' || decided(a)) return false;
  if (a.rx && !a.rx.allowed) return false;
  const closes = rxClosesAt(a);
  return closes !== null && now < closes;
}
export function rxDispatchAllowed(a: RxInput, now = serverNow()): boolean { return rxConsultationStarted(a, now) || rxWindowOpen(a, now); }
/** Hours left in a completed consultation's 24-hour prescription window. */
export function rxHoursLeft(a: RxInput, now = serverNow()): number | null {
  const closes = rxClosesAt(a);
  if (closes === null) return null;
  return Math.max(0, Math.ceil((closes - now) / 3600000));
}
/** Under an hour left: pages after the deadline are refused. */
export function rxClosingSoon(a: RxInput, now = serverNow()): boolean {
  if (a.status !== 'COMPLETED') return false;
  const closes = rxClosesAt(a);
  return closes !== null && now < closes && closes - now < 3600000;
}
/** The Rx screen's list: completed consultations awaiting a prescription,
 * fewest hours left first, plus the consultation opened from its room. */
export function rxCandidates<T extends RxInput & {id:string}>(appointments: T[], opened: T | null, now = serverNow()): T[] {
  const awaiting = appointments.filter(a => rxWindowOpen(a, now)).sort((x, y) => (rxHoursLeft(x, now) ?? 0) - (rxHoursLeft(y, now) ?? 0));
  return opened && rxDispatchAllowed(opened, now) && !awaiting.some(a => a.id === opened.id) ? [opened, ...awaiting] : awaiting;
}
/** A sent prescription takes correction notes for 7 days (the server decides). */
export function rxCorrectable(a: RxInput, now = serverNow()): boolean {
  const ended = Date.parse(a.completed_at ?? '') || Date.parse(a.end_time);
  return a.status === 'COMPLETED' && a.clinical_outcome === 'COMPLETED_WITH_RX' && Number.isFinite(ended) && now < ended + 7 * RX_WINDOW_MS;
}
/** Why [a] cannot take a prescription now (empty when it can). */
export function rxBlockedReason(a: RxInput & {patient_display_name?:string}, now = serverNow()): string {
  if (rxDispatchAllowed(a, now)) return '';
  if (a.rx?.message) return a.rx.message;
  const who = a.patient_display_name || 'this consultation';
  if (decided(a)) return `The prescription decision for ${who} is already recorded and cannot be changed.`;
  if (a.status === 'COMPLETED') return `The 24-hour prescription window for ${who} has closed.`;
  return `A prescription for ${who} can be sent once the consultation has started.`;
}
/** The Start/Join action. A video room is offered only inside the
 * server-authorized join window (opening/closing decided by the backend);
 * outside it there is no active Join/Start/Retry at all. */
export function consultationAction(a: ActionInput, now=Date.now()): 'chat'|'call'|null {
  const intent = consultationIntent(a, now);
  if (intent === 'call' && joinGate(a.join, now).state !== 'open') return null;
  return intent;
}
export function consultationActionLabel(a: ActionInput, now=Date.now()): string {
  const action = consultationAction(a, now);
  if (action === 'chat') return 'Start chat consultation';
  if (action === 'call') return 'Start video consultation';
  if (a.modality === 'VIDEO' && a.join) {
    const gate = joinGate(a.join, now);
    if (gate.state === 'locked') return lockedMessage(gate, now) ?? 'Consultation unavailable';
    if (gate.state === 'closed') return 'Joining window closed';
  }
  return 'Consultation unavailable';
}
/** A booked consultation with nothing left to start: finished, missed, or its
 * joining window or chat time is over. The schedule then shows how it ended
 * instead of "Booked" and "Not open yet". */
export function consultationOver(a: ActionInput & {missed_at?:string|null}, now=Date.now()): boolean {
  if (isMissed(a) || !['CONFIRMED','WAITING','IN_CONSULTATION'].includes(a.status)) return true;
  if (a.modality === 'CHAT') return Boolean(a.chat_locked) || Boolean(a.chat_expires_at && Date.parse(a.chat_expires_at) <= now);
  return a.status !== 'IN_CONSULTATION' && Boolean(a.join) && joinGate(a.join, now).state === 'closed';
}
export function chatActionLabel(c: Conversation, now=Date.now()): string {
  return chatLocked(c,now) ? 'View consultation history' : c.modality==='CHAT' && !c.last_message_at ? 'Start chat consultation' : 'Open chat';
}
/** The chat's own time is over (product owner, 2026-11-20: a chat consultation closes when its booked slot ends; a video consultation keeps a 24-hour follow-up chat). */
export function chatExpired(chat: Conversation, now = Date.now()): boolean { const end = Date.parse(chat.expires_at); return !Number.isFinite(end) || end <= now; }
export function chatLocked(chat: Conversation, now = Date.now()): boolean { return ['CANCELLED','EXPIRED','PREMATURE_TERMINATION','DISPUTED'].includes(chat.appointment_status ?? '') || chat.is_locked || !Number.isFinite(Date.parse(chat.expires_at)) || Date.parse(chat.expires_at) <= now; }
export function safeBackendPath(path: string, method: string): boolean {
  const id = '[0-9a-fA-F-]{36}';
  const routes: [string, string][] = [
    ['GET|POST', 'doctor/articles'], ['GET|PATCH', `doctor/articles/${id}`], ['POST', `doctor/articles/${id}/(?:publish|archive|cover)`], ['GET|POST', 'doctor/verification/submissions'],
    ['GET|PATCH', 'doctor/profile'], ['POST|DELETE', 'doctor/profile/photo'], ['POST', 'auth/change-password'], ['GET|PUT', 'doctor/duty'], ['GET|POST', 'doctor/slots'],
    ['DELETE|PATCH', `doctor/slots/${id}`], ['GET', 'doctor/appointments'], ['GET', `appointments/${id}/conversation`], ['POST', `appointments/${id}/trace-ack`], ['GET', 'doctor/chats'],
    ['GET', `doctor/appointments/${id}/patient-history(?:/${id})?`],
    ['GET', `doctor/consultations/${id}/summary`], ['GET', 'doctor/qna/questions'],
    ['POST', `doctor/qna/questions/${id}/answers`],
    ['POST', `chat/${id}/attachments`], ['GET', `chat/${id}/messages/${id}/attachment`],
    ['GET|POST', `chat/${id}/messages`], ['POST', `chat/${id}/read`], ['POST', `consultations/${id}/(?:complete|complete-no-rx|end-call|prescription|prescription/corrections)`],
    ['GET', `consultations/${id}/prescription`],
    ['POST', `consultations/${id}/(?:rtc-token|telemetry|telemetry/events)`],
    ['GET', `consultations/${id}/join-eligibility`],
    ['GET', 'notifications(?:/unread-count)?'], ['POST', `notifications/(?:read-all|${id}/read)`],
  ];
  return routes.some(([methods, pattern]) => new RegExp(`^(?:${methods})$`).test(method) && new RegExp(`^(?:${pattern})$`).test(path));
}

/** Retain a selected historical encounter even beyond the loaded operational page. */
export function consultationContext(appointments: Appointment[], id: string | undefined, selected?: Appointment): Appointment | undefined {
  if (!id) return undefined;
  return appointments.find(a => a.id === id) || (selected?.id === id ? selected : undefined);
}

/** Order UTC/offset instants without losing PostgreSQL microsecond precision. */
export function compareMessageInstants(left: string, right: string): number {
  const a=Date.parse(left),b=Date.parse(right);
  if (!Number.isFinite(a) || !Number.isFinite(b)) return left.localeCompare(right);
  const tail=(value:string)=>Number((value.match(/\.(\d+)(?:Z|[+-])/i)?.[1] || '').padEnd(6,'0').slice(3,6));
  return a-b || tail(left)-tail(right);
}

// Preserve the BFF query boundary; selected-day reads are specific to Doctor slots.
export function allowedProxyQuery(path:string, query:URLSearchParams):boolean {
  const allowed=new Set(['limit','offset','status','month','view','before_time','before_id','after_time','after_id']);
  if(path==='doctor/slots')allowed.add('day');
  return [...query.keys()].every(key=>allowed.has(key));
}

/** GHI programme (product owner, 2026-12-04): the server records a consultation
 * that never took place once its joining window closed (`missed_at`), without
 * changing its CONFIRMED status. Held later, the marker is cleared. */
export function isMissed(a: { status: string; missed_at?: string | null }): boolean {
  return Boolean(a.missed_at) && ['CONFIRMED', 'WAITING'].includes(a.status);
}
