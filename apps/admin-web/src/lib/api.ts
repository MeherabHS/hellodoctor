// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { tr } from './i18n/core.ts';
import { createKeptAnswers, createSoftReads } from './inflight.mjs';
import { adminFetch, timeLimited } from './adminQueue.mjs';
import { FILE_PEOPLE, type LetterCounts, type Names } from './directoryFile.ts';
import { signedFetch } from './session-key.ts';
import { clearStepUpExpiry, confirmStepUp, isReauthRequired } from './stepUp.mjs';
// API client connecting HelloDoctor Admin Portal to the Axum Rust Backend.
//
// Every call goes through this Next.js server's own same-origin proxy
// (`/api/proxy/*`, see src/app/api/proxy/[...path]/route.ts), never directly
// to the backend — the browser never holds a bearer token at all; the proxy
// attaches it server-side from an HttpOnly cookie. This is the BFF pattern:
// it exists specifically so a token can never be read by client-side
// JavaScript (and therefore never exfiltrated via an XSS payload the way a
// `localStorage`-stored token could be).
export const API_BASE = "/api/proxy";

export interface ApiResponse<T> {
  success: boolean;
  data: T;
  error?: string;
}

export interface AdminOverview {
  total_doctors: number;
  on_duty_doctors: number;
  pending_professional_verification: number;
  active_consultations: number;
  total_patients: number;
  pending_grievances: number;
  unresolved_traces: number;
  system_health: "OPTIMAL" | "DEGRADED";
  pending_peers?: number;
  oldest_approval_hours?: number | null;
  oldest_complaint_hours?: number | null;
}

export interface AdminDoctor {
  id: string;
  user_id: string;
  full_name: string;
  license_number: string;
  license_authority: string;
  primary_specialty: string;
  experience_years: number;
  current_hospital: string;
  residential_address: string;
  verified_phone: string;
  qualifications: string[];
  is_on_duty: boolean;
  is_verified: boolean; // derived compatibility only
  professional_verification_status: "PENDING" | "VERIFIED" | "REJECTED" | "REVOKED";
  license_country: string;
  consultations_count: number;
}

export interface DoctorDossier {
  id: string;
  full_name: string;
  license_number: string;
  license_authority: string;
  license_country: string;
  primary_specialty: string;
  experience_years: number;
  current_hospital: string;
  residential_address: string;
  verified_phone: string;
  qualifications: string[];
  is_on_duty: boolean;
  is_verified: boolean; // derived compatibility only
  professional_verification_status: "PENDING" | "VERIFIED" | "REJECTED" | "REVOKED";
  encounters: Array<{
    appointment_id: string;
    appointment_number: string;
    patient_name: string;
    modality: string;
    status: string;
    created_at: string;
    clinical_outcome: string | null;
  }>;
  disciplinary_warnings: string[];
  /** "YYYY-MM-DD"; null when never given. An older server leaves it out. Never in a list. */
  date_of_birth?: string | null;
  /** Booked consultations still ahead, soonest first. An older server leaves it out. */
  open_bookings?: OpenBooking[];
}

export interface OpenBooking {
  appointment_id: string;
  appointment_number: string;
  patient_id: string;
  patient_name: string;
  /** An older server leaves it out. */
  doctor_name?: string;
  modality: string;
  status: string;
  start_time: string;
  end_time: string;
}

export interface CommandTelemetry {
  active_specialists: number;
  completed_today: number;
  active_sessions_count: number;
  active_streams: Array<{
    session_id: string;
    appointment_id: string;
    channel_name: string;
    doctor_name: string;
    patient_name: string;
    started_at: string | null;
    packet_loss_percent: string | null;
    rtt_ms: number | null;
    connection_state: string;
    session_status?: string;
    recovery_state?: string;
    empty_room_deadline?: string | null;
    interruption_time?: string | null;
    patient_present?: boolean;
    doctor_present?: boolean;
    patient_presence_sequence?: number;
    doctor_presence_sequence?: number;
    needs_review?: boolean;
    timeline_url?: string;
    /** Join window closed and nobody in the room: not live, left unclosed. */
    room_closed?: boolean;
    /** Still running: open, not awaiting review, join window not over. */
    ongoing?: boolean;
    join_window_closes_at?: string | null;
    /** The consultation trace is deleted this many days after each event. */
    trace_retention_days?: number;
    trace_event_count?: number;
    trace_expires_at?: string;
    /** A grievance holds the trace past its normal deletion. */
    trace_on_hold?: boolean;
    provider_presence_summary?: {
      source: string;
      patient_present: boolean;
      doctor_present: boolean;
      patient_sequence: number;
      doctor_sequence: number;
    };
  }>;
  needs_review_count?: number;
  /** Peer chat/call sessions running now. */
  peer_ongoing_count?: number;
  /** Peer sessions with activity in the tracking window (times, statuses and counts only). */
  peer_sessions?: PeerTrackingRow[];
  /** Prescriptions to follow up (no clinical content). */
  rx_follow_ups?: RxFollowUpRow[];
}

export interface RxFollowUpRow {
  kind: 'WINDOW_CLOSED_NO_DECISION' | 'JOIN_SIGNAL_MISSING';
  appointment_id: string;
  appointment_number: string;
  doctor_name: string;
  modality: string;
  ended_at: string | null;
  closed_at: string | null;
  slot_start: string;
}

export interface PeerTrackingRow {
  request_id: string; peer_id: string; peer_name: string; patient_name: string;
  support_type: 'CHAT' | 'CALL'; status: string;
  start_time: string; end_time: string; requested_at: string;
  decided_at: string | null; completed_at: string | null; cancelled_at: string | null;
  messages: number; last_message_at: string | null;
  call_status: string | null; call_started_at: string | null; call_ended_at: string | null;
  patient_present: boolean; peer_present: boolean;
  ongoing: boolean; last_activity_at: string; tracked_until: string; timeline_url: string;
}

export interface AdminSlot {
  id: string;
  doctor_id: string;
  doctor_name: string;
  start_time: string;
  end_time: string;
  status: "AVAILABLE" | "BLOCKED" | "BOOKED" | "CANCELLED";
  created_at: string;
}

export interface AdminPatient {
  id: string;
  user_id: string;
  full_name: string;
  date_of_birth: string;
  gender: string;
  consultations_count: number;
  video_count: number;
  chat_count: number;
  last_consult_at: string | null;
  created_at: string;
}

export interface PatientDossier {
  patient: AdminPatient;
  encounters: Array<{
    appointment_id: string;
    appointment_number: string;
    doctor_name: string;
    modality: string;
    status: string;
    created_at: string;
    clinical_outcome: string | null;
  }>;
  vault_records: Array<{
    id: string;
    appointment_id: string;
    page_number: number;
    mime_type: string;
    file_size_bytes: number;
    security_status: string;
    created_at: string;
  }>;
  /** Null for a family member, who has no account of their own. */
  account_active: boolean | null;
  open_bookings_count: number;
  /** Those of the account and its family, soonest first. An older server leaves it out. */
  open_bookings?: OpenBooking[];
}

export interface PendingDoctorVerification {
  id: string;
  full_name: string;
  license_number: string;
  license_authority: string;
  qualifications: string[];
  primary_specialty: string;
  experience_years: number;
  current_hospital: string;
  verified_phone: string;
  is_verified: boolean; // derived compatibility only
  professional_verification_status: "PENDING" | "VERIFIED" | "REJECTED" | "REVOKED";
  license_country: string;
  created_at: string;
}

/** A flagged prescription. Deliberately without the patient's name or the
 *  doctor's notes: the Admin console never shows a patient's clinical
 *  information (product rule), even if a server still sends those fields. */
export interface ComplianceAlert {
  id: string;
  rx_number: string;
  doctor_name: string;
  category: string;
  flag_reason: string;
  created_at: string;
  status: string;
}

export interface AdminGrievance {
  id: string;
  grievance_number: string;
  patient_id: string;
  patient_name: string;
  consultation_id: string;
  doctor_name: string;
  target_type: "DOCTOR" | "SYSTEM";
  category: string;
  claim_summary: string;
  status: "PENDING_REVIEW" | "UNDER_INVESTIGATION" | "WARNED" | "DISMISSED";
  created_at: string;
  telemetry: {
    duration_seconds: number;
    packet_loss_percent: string | null;
    rtt_ms: number | null;
    connection_state: string;
    premature_end: boolean;
    prescription_issued: boolean;
  } | null;
}

/**
 * A request the backend (or this portal's proxy) answered with an error.
 * The message is unchanged from the plain `Error` thrown before, so callers
 * that read it keep working; the numeric `status` lets the incident reporter
 * recognise it as an API answer and never report it as an unexpected client
 * exception if a caller leaves it unhandled (client-incidents.ts `unexpected`).
 */
export class ApiRequestError extends Error {
  readonly status: number;
  constructor(status: number, message: string) {
    super(message);
    this.name = 'ApiRequestError';
    this.status = status;
  }
}

// Network Request Helper
let runtimeGeneration=0;
// Identical reads share one request while in flight and reuse its answer for
// 3 s (below every polling interval). Any write clears it, so the next read
// after a change always comes from the server.
const SOFT_READ_TTL_MS=3000;
const inflightReads=createSoftReads(SOFT_READ_TTL_MS);
/**
 * The results an Admin has looked at (product owner, 2027-01-02): going back to
 * a county or a period within 5 minutes shows them at once and asks nobody. The
 * page says when they were counted. What this Admin changes drops them all.
 */
const keptResults=createKeptAnswers<ProgrammeResults>(5*60_000,30);
export function clearAdminRuntime(){runtimeGeneration++;inflightReads.clear();keptResults.clear();}
/** For writes that go around request() (media uploads). */
export function clearSoftReads(){inflightReads.clear();}
/** `wanted`: asks again while the service is still counting and the page waits. */
type Options=RequestInit&{wanted?:()=>boolean};
export function request<T>(path:string,options?:Options):Promise<T>{
 if((options?.method??'GET').toUpperCase()==='GET'){
  return !options?.signal&&!options?.headers&&!options?.wanted
   ? inflightReads.run(`${runtimeGeneration}:${path}`,()=>performRequest<T>(path,options)) : performRequest<T>(path,options);
 }
 // A note in the Activity Log changes no figure.
 const changed=()=>{inflightReads.clear();if(!path.startsWith('/admin/audit/'))keptResults.clear();};
 changed();
 return performRequest<T>(path,options).finally(changed);
}
/** `POST /admin/reauth` for <StepUpDialog/>; never re-prompts itself. */
export function confirmAdminPassword(currentPassword: string): Promise<{ valid_for_seconds?: number }> {
  return performRequest('/admin/reauth', {method: 'POST', body: JSON.stringify({current_password: currentPassword})}, true);
}
async function performRequest<T>(path: string, options?: Options, steppedUp = false): Promise<T> {
  const generation=runtimeGeneration;
  const url = `${API_BASE}${path}`;
  // Admin routes share the backend's two-request admission lane: queue them
  // (and retry reads it turned away) rather than racing into 503s.
  const send = path.startsWith("/admin") ? adminFetch
    : (address: string, init: RequestInit) => signedFetch(address, timeLimited(init));
  const res = await send(url, {
    ...options,
    headers: {
      "Content-Type": "application/json",
      "X-Request-Id": crypto.randomUUID(),
      "X-Client-Type": "ADMIN_WEB",
      ...(options?.headers || {}),
    },
    credentials: "include",
    cache: "no-store",
  });

  if(generation!==runtimeGeneration)throw new DOMException('Account changed','AbortError');
  if (res.status === 401 && typeof window !== "undefined") {
    // Session cookie missing/expired and the proxy's own silent-refresh
    // attempt also failed — send the admin back to login rather than
    // surfacing a confusing in-page error.
    // Clear the authenticated document/runtime rather than retaining its caches.
    window.location.assign(new URL('/login', window.location.origin).href);
    throw new ApiRequestError(401, "Not authenticated.");
  }

  if (!res.ok) {
    const errorBody = await res.text();
    // The proxy answered because the backend did not; the backend has no
    // incident of its own for this, so the browser reports it.
    const proxyCode = /"code":"(BACKEND_UNAVAILABLE|BACKEND_TIMEOUT)"/.exec(errorBody)?.[1];
    if (proxyCode && typeof window !== "undefined") {
      const route = `${(options?.method ?? "GET").toUpperCase()} /api/v1${path.split("?")[0]}`;
      void import("./diagnostics").then(m => m.transportFailure(proxyCode === "BACKEND_TIMEOUT" ? "GATEWAY_504" : "GATEWAY_503", route)).catch(() => {});
    }
    // Sensitive decisions need a fresh password: ask once, then retry once.
    if (!steppedUp && typeof window !== "undefined" && isReauthRequired(res.status, errorBody)) {
      clearStepUpExpiry();
      if (await confirmStepUp()) return performRequest<T>(path, options, true);
      throw new ApiRequestError(res.status, tr('stepUp.cancelled'));
    }
    throw new ApiRequestError(res.status, `API Error [${res.status}]: ${errorBody}`);
  }

  const json: ApiResponse<T> = await res.json();
  return json.data;
}


// Admin API Methods
export async function getAdminOverview(): Promise<AdminOverview> {
  return request<AdminOverview>("/admin/overview");
}

/** Referrals per Peer Navigator (staff name and counts; never a patient). */
export interface PeerReferralRow { peer_id: string; peer_name: string; referrals: number; booked: number; held: number; held_percent: number | null }

/** One Peer Navigator's referrals: `held` + `open` + `not` are all of them. */
export interface ReferralSums { referrals: number; held: number; open: number; not: number }
export interface PeerReferrals extends ReferralSums { id: string; peer_name: string; county: string }
export type PeerSort = 'referrals' | 'held' | 'not' | 'fewest' | 'name';
export async function getProgrammePeers(query: ResultsQuery & { q?: string; works_in?: string; sort?: PeerSort } & PartAsked): Promise<DirectoryPart<PeerReferrals, ReferralSums & { peers: number }>> {
  return request(directoryPath('/admin/programme-peers', query));
}
/** Peer Navigators to decide on, one part at a time. */
export interface PeerApplicationTotals { all: number; pending: number; approved: number; rejected: number; suspended: number }
export async function getPeerApplications(query: { q?: string; status?: string } & PartAsked): Promise<DirectoryPart<AdminPeer, PeerApplicationTotals>> {
  return request(directoryPath('/admin/peers/page', query));
}
/** Every visit is in exactly one group. */
export interface VisitGroups { held: number; open: number; cancelled: number; unanswered: number; missed: number; all: number }
export interface ResultCounts {
  reached: number; by_doctor: number; by_peer: number; by_both: number; new_patients: number;
  visits: { doctor: VisitGroups; peer: VisitGroups }; held: number; missed: number; attendance: number | null;
  referrals: number; referrals_held: number; referrals_open: number; referrals_not: number;
  /** Of `referrals_not`: made less than 30 days ago. */
  referrals_has_time: number; referral_rate: number | null;
  came_back: number; first_time: number; came_back_rate: number | null;
  wait_hours: number | null; wait_doctor: number | null; wait_peer: number | null;
}
/** A month in Kenya, the newest first. */
export interface ProgrammeMonth { month: string; so_far: boolean; reached: number; held: number; new_patients: number }
export interface ProgrammeResults {
  /** Counted once for every Admin who looks; at most one count a minute. */
  counted_at: string;
  now: ResultCounts; before: ResultCounts | null;
  // The rest is not for a Content Admin.
  counties?: { county: string | null; reached: number; new_patients: number; held: number; missed: number; attendance: number | null }[];
  ages?: { bands: { band: string; female: number | null; male: number | null }[]; other: number | null; small_groups: number; fewer_than: number; total: number };
  months?: ProgrammeMonth[];
  /** Five peers and one sum for all the others: the same size however many there are. */
  peers?: { all: number; without: number; top: PeerReferrals[]; others: ReferralSums & { count: number } };
}
export type ResultsQuery = { days?: number; period?: 'all'; from?: string; to?: string; county?: string };
/** `key`: the question and the day it is asked on. */
export const seenResults = (key: string): ProgrammeResults | undefined => keptResults.get(key);
export async function getProgrammeResults(key: string, q: ResultsQuery, wanted: () => boolean): Promise<ProgrammeResults> {
  const path = `/admin/programme-results?${new URLSearchParams(Object.entries(q).map(([k, v]) => [k, String(v)]))}`;
  return seenResults(key) ?? keptResults.load(key, () => request<ProgrammeResults>(path, { wanted }));
}
/** The Refresh button: asks the server, whatever was seen before. */
export function refreshProgrammeResults(key: string, q: ResultsQuery): Promise<ProgrammeResults> {
  keptResults.drop(key);
  return getProgrammeResults(key, q, () => true);
}
/** Every month since the first visit, for a file. */
export async function getProgrammeMonths(): Promise<ProgrammeMonth[]> {
  return request<ProgrammeMonth[]>('/admin/programme-months');
}

export async function getAdminDoctors(): Promise<AdminDoctor[]> {
  return request<AdminDoctor[]>("/admin/doctors");
}

export async function createDoctor(payload: {
  full_name: string;
  license_number: string;
  primary_specialty: string;
  experience_years: number;
  current_hospital: string;
  verified_phone: string;
  residential_address?: string;
  qualifications?: string[];
}): Promise<any> {
  return request<any>("/admin/doctors", {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

export async function getDoctorDossier(id: string): Promise<DoctorDossier> {
  return request<DoctorDossier>(`/admin/doctors/${id}/dossier`);
}

export async function getCommandTelemetry(): Promise<CommandTelemetry> {
  return request<CommandTelemetry>("/admin/command/telemetry");
}

export async function resolveConsultationRecovery(
  sessionId: string,
  outcome: "RESOLVED_NO_SETTLEMENT",
  reason: string
): Promise<{ resolution_id: string; result: string }> {
  return request<{ resolution_id: string; result: string }>(`/admin/consultations/${encodeURIComponent(sessionId)}/recovery-resolution`, {
    method: "POST",
    body: JSON.stringify({ outcome, reason }),
  });
}

/** One day (`YYYY-MM-DD`, Kenya), or the last 30 days and everything after. */
export async function getAdminSlots(date: string): Promise<AdminSlot[]> {
  return request<AdminSlot[]>(`/admin/slots${date ? `?date=${encodeURIComponent(date)}` : ''}`);
}

export async function toggleSlot(slot_id: string, action: "BLOCK" | "UNBLOCK"): Promise<{ slot_id: string; status: AdminSlot['status'] }> {
  return request<{ slot_id: string; status: AdminSlot['status'] }>("/admin/slots", {
    method: "POST",
    body: JSON.stringify({ slot_id, action }),
  });
}

export async function createSlot(
  doctor_id: string,
  start_time: string,
  end_time: string
): Promise<any> {
  return request<any>("/admin/slots", {
    method: "POST",
    body: JSON.stringify({ doctor_id, start_time, end_time }),
  });
}

/** Which part of a directory is asked for. */
export interface PartAsked { limit: number; offset: number }
/** One part of a directory. `totals` counts everybody, only `matching` follows the search and the filters. */
export interface DirectoryPart<Person, Totals> { totals: Totals & { matching: number }; people: Person[] }

/** The address of a directory, without the filters that are not used. */
const directoryPath = (path: string, query: object) =>
  `${path}?${new URLSearchParams(Object.entries(query).filter(([, v]) => v !== undefined && v !== '').map(([k, v]) => [k, String(v)]))}`;

/** Which people of a directory go into its PDF, and their order when it is not the directory's own. */
export interface FileAsked { names_from?: string; names_to?: string; order?: 'name' }
/** What the PDF of a directory reads: how many people are listed under each letter, then the chosen people in one request. */
const directoryFile = <Query extends object, Person>(path: string, people: string) => ({
  letters: async (query: Query) => (await request<{ letters: LetterCounts }>(directoryPath(path, { ...query, only: 'letters' }))).letters,
  // One more than a file holds shows that there are too many.
  people: async (query: Query & FileAsked) => (await request<Record<string, Person[]>>(directoryPath(path, { ...query, only: 'people', limit: FILE_PEOPLE + 1 })))[people],
});

export interface PatientDirectoryQuery { q?: string; gender?: string; age_from?: number; age_to?: number; activity?: string }
export interface PatientDirectoryTotals { patients: number; active: number; video: number; chat: number; genders: string[] }
export async function getPatientDirectory(query: PatientDirectoryQuery & PartAsked): Promise<DirectoryPart<AdminPatient, PatientDirectoryTotals>> {
  const { totals, patients } = await request<{ totals: PatientDirectoryTotals & { matching: number }; patients: AdminPatient[] }>(directoryPath('/admin/patient-directory', query));
  return { totals, people: patients };
}
export const patientFile = directoryFile<PatientDirectoryQuery, AdminPatient>('/admin/patient-directory', 'patients');

export async function getDoctorDirectory(query: { q?: string } & PartAsked): Promise<DirectoryPart<AdminDoctor, { doctors: number }>> {
  const { totals, doctors } = await request<{ totals: { doctors: number; matching: number }; doctors: AdminDoctor[] }>(directoryPath('/admin/doctor-directory', query));
  return { totals, people: doctors };
}
export const doctorFile = directoryFile<{ q?: string }, AdminDoctor>('/admin/doctor-directory', 'doctors');

export async function getPatientDossier(id: string): Promise<PatientDossier> {
  return request<PatientDossier>(`/admin/patients/${id}/dossier`);
}

export interface DataRightsOutcome {
  outcome: "HARD_DELETED" | "ANONYMIZED" | "PENDING";
  job_id?: string;
}

/** Needs the Admin's own password every time (product owner, 2026-12-28). */
export async function executePatientDataRights(id: string, reason: string, password: string): Promise<DataRightsOutcome> {
  return request<DataRightsOutcome>(`/admin/patients/${id}/data-rights/erase`, {
    method: "POST",
    body: JSON.stringify({ reason, current_password: password }),
  });
}

export async function executeDoctorDataRights(id: string, reason: string): Promise<DataRightsOutcome> {
  return request<DataRightsOutcome>(`/admin/doctors/${id}/data-rights/erase`, {
    method: "POST",
    body: JSON.stringify({ reason }),
  });
}

export async function getPendingDoctorVerifications(): Promise<PendingDoctorVerification[]> {
  return request<PendingDoctorVerification[]>("/admin/doctors/pending-verification");
}

/** Documents a doctor uploaded while pending or when resubmitting after a rejection. */
export interface VerificationSubmission {
  id: string; message: string | null; previous_status: 'PENDING' | 'REJECTED'; previous_note: string | null; created_at: string;
  documents: { id: string; mime_type: string; size_bytes: number; created_at: string }[];
}
export async function getVerificationSubmissions(doctorId: string): Promise<VerificationSubmission[]> {
  return request<VerificationSubmission[]>(`/admin/doctors/${doctorId}/verification-submissions`);
}

export async function verifyDoctorProfessionalRegistration(id: string, note?: string): Promise<any> {
  return request<any>(`/admin/doctors/${id}/verify`, {
    method: "POST",
    body: JSON.stringify({ note: note || "Verified by medical administrator" }),
  });
}

export async function rejectDoctorProfessionalRegistration(id: string, note?: string): Promise<any> {
  return request<any>(`/admin/doctors/${id}/reject`, {
    method: "POST",
    body: JSON.stringify({ note: note || "Rejected by medical administrator" }),
  });
}

/** Withdraws a verified doctor ("revoke") or puts a withdrawn one back. The reason is required. */
export async function changeDoctorStanding(id: string, action: 'revoke' | 'reinstate', reason: string): Promise<{ professional_verification_status: AdminDoctor['professional_verification_status'] }> {
  return request(`/admin/doctors/${id}/${action}`, { method: "POST", body: JSON.stringify({ reason }) });
}

export async function getComplianceAlerts(): Promise<ComplianceAlert[]> {
  return request<ComplianceAlert[]>("/admin/compliance/alerts");
}

// System Error Service — the dedicated `system_error_logs` admin surface
// (distinct from `/admin/logs`'s audit trail above). This is where genuine
// backend crashes/exceptions land, with a stable `trace_id`/`subsystem`/
// `component`/`error_code` identity (the admin panel's "codename") and,
// where the backend could capture one, a real `stack_trace` source-code
// location (the "code snippet"). See `docs/ERROR_HANDLING.md` §3 and
// `services/backend/src/system_error.rs`.
export interface SystemErrorLog {
  /** An app's own crash report has every field; a refused request (`source: 'request'`) has only the app and its build. */
  client_context?: {client:string;error_type?:string;screen?:string;operation?:string;app_version?:string;build_number?:string|null;platform?:string;backend_reference?:string|null;startup_reference?:string|null;source?:string} | null;
  id: string;
  trace_id: string;
  subsystem: string;
  component: string;
  severity: "INFO" | "WARNING" | "ERROR" | "CRITICAL";
  action_attempted: string;
  error_message: string;
  stack_trace: string | null;
  impacted_user_id: string | null;
  error_code: string | null;
  fingerprint: string | null;
  http_status: number | null;
  endpoint: string | null;
  occurrence_count: number;
  first_seen_at: string;
  last_seen_at: string;
  status: "OPEN" | "ACKNOWLEDGED" | "RESOLVED" | "IGNORED";
  acknowledged_by: string | null;
  acknowledged_at: string | null;
  resolved_by: string | null;
  resolved_at: string | null;
  resolution_note: string | null;
  logged_at: string;
}

export interface SystemErrorListResult {
  items: SystemErrorLog[];
  page: number;
  page_size: number;
  total: number;
  open_count: number;
  open_critical_count: number;
  /** Whole-table counts (see lib/incidentSummary.ts); absent from older backends. */
  summary?: unknown;
  /** The account each `impacted_user_id` belongs to (role and name); absent from older backends. */
  impacted_accounts?: Record<string, IncidentAccount>;
}

export interface IncidentAccount {
  role: 'PATIENT' | 'DOCTOR' | 'PEER' | string;
  name: string;
}

export async function getSystemErrors(query: {
  search?: string;
  severity?: string;
  status?: string;
  subsystem?: string;
  page?: number;
  page_size: number;
}): Promise<SystemErrorListResult> {
  return request<SystemErrorListResult>(directoryPath('/admin/system-errors', query));
}

export async function getSystemErrorDetail(id: string): Promise<SystemErrorLog> {
  return request<SystemErrorLog>(`/admin/system-errors/${id}`);
}

export async function acknowledgeSystemError(id: string): Promise<any> {
  return request<any>(`/admin/system-errors/${id}/acknowledge`, { method: "POST" });
}

export async function resolveSystemError(id: string, resolution_note?: string): Promise<any> {
  return request<any>(`/admin/system-errors/${id}/resolve`, {
    method: "POST",
    body: JSON.stringify({ resolution_note: resolution_note || null }),
  });
}


export async function getAdminGrievances(): Promise<AdminGrievance[]> {
  return request<AdminGrievance[]>("/admin/grievances");
}

export async function adjudicateGrievanceWarn(
  id: string,
  audit_notes: string
): Promise<any> {
  return request<any>(`/admin/grievances/${id}/warn`, {
    method: "POST",
    body: JSON.stringify({ audit_notes }),
  });
}

export async function adjudicateGrievanceDismiss(
  id: string,
  audit_notes: string
): Promise<any> {
  return request<any>(`/admin/grievances/${id}/dismiss`, {
    method: "POST",
    body: JSON.stringify({ audit_notes }),
  });
}

export interface InvestigationEvent {
 id:string; event_type?:string; action?:string; event_time_server?:string; created_at?:string;
 actor_user_id?:string; actor_role?:string; auth_session_id?:string; request_id?:string; trace_id?:string;
 resource_type?:string; resource_id?:string; result?:string; reason_code?:string;
 safe_metadata?:Record<string,unknown>; expires_at?:string; client_type?:string; client_build?:string;
}
export interface GrievanceInvestigation {
 grievance_id:string; facts:Record<string,unknown>; trace_events:InvestigationEvent[]; audit_events:InvestigationEvent[];
 records:Record<string,Record<string,unknown>[]>; preservation_holds:Record<string,unknown>[];
 telemetry:Record<string,unknown>; semantics:string;
 event_page?:{snapshot_at:string;total:number;has_more:boolean;next:{time:string;id:string;source:string}|null};
 record_page?:{offset:number;limit:number;totals:Record<string,number>};
}
export function getGrievanceInvestigation(id:string,page:Record<string,string|number|boolean>={}) {
 const query=new URLSearchParams(Object.entries({event_limit:50,record_limit:50,...page}).map(([key,value])=>[key,String(value)]));
 return request<GrievanceInvestigation>(`/admin/grievances/${encodeURIComponent(id)}/timeline?${query}`);
}
export function rescheduleAppointment(id:string,slot_id:string,reason:string,grievance_id:string) {
 return request(`/admin/appointments/${encodeURIComponent(id)}/reschedule`,{method:'POST',body:JSON.stringify({slot_id,reason,grievance_id})});
}

export interface BookableDoctorSlot {id:string;start_time:string;end_time:string;status:string}
export function getBookableDoctorSlots(doctor:string){return request<BookableDoctorSlot[]>(`/doctors/${encodeURIComponent(doctor)}/slots`);}

// Admin Campaigns (Milestones 6B + 6C) — draft/review/approval lifecycle,
// scheduling/pause/resume/cancel, dispatch monitoring. Dispatch itself is a
// backend scheduler pass; nothing here ever sends anything directly.
export type CampaignAudience = "PATIENTS" | "DOCTORS" | "BOTH";
export type CampaignStatus =
  | "DRAFT"
  | "PENDING_REVIEW"
  | "APPROVED"
  | "SCHEDULED"
  | "SENDING"
  | "PAUSED"
  | "COMPLETED"
  | "CANCELLED";

export interface CampaignContent {
  title_en: string;
  title_sw: string;
  body_en: string;
  body_sw: string;
  audience: CampaignAudience;
}

export interface Campaign extends CampaignContent {
  id: string;
  created_by: string;
  status: CampaignStatus;
  version: number;
  content_version: number;
  approved_content_version: number | null;
  approved_by: string | null;
  approved_at: string | null;
  created_at: string;
  updated_at: string;
  scheduled_for: string | null;
  sending_started_at: string | null;
  paused_at: string | null;
  completed_at: string | null;
  cancelled_at: string | null;
}

export interface CampaignStats {
  status: CampaignStatus;
  audience_count: number;
  queued: number;
  sent_to_provider: number;
  deferred_by_preference_or_quiet_hours: number;
  retry_pending: number;
  permanently_failed: number;
  sending_started_at: string | null;
  completed_at: string | null;
  cancelled_at: string | null;
}

/** The most the service gives at once. */
const CAMPAIGN_PAGE = 50;
/** All of them: the page searches and filters what it has here. It used to have
 * only the newest 20, and an older draft was nowhere (EC-37). */
export async function listCampaigns(status?: CampaignStatus): Promise<Campaign[]> {
  // By id: one made meanwhile moves the others down.
  const found = new Map<string, Campaign>();
  for (let offset = 0; offset < 1000; offset += CAMPAIGN_PAGE) {
    const query = new URLSearchParams({ ...(status ? { status } : {}), limit: String(CAMPAIGN_PAGE), offset: String(offset) });
    const page = await request<Campaign[]>(`/admin/campaigns?${query}`);
    for (const campaign of page) found.set(campaign.id, campaign);
    if (page.length < CAMPAIGN_PAGE) break;
  }
  return [...found.values()];
}
export function getCampaign(id: string) {
  return request<Campaign>(`/admin/campaigns/${encodeURIComponent(id)}`);
}
export function getCampaignAudiencePreview(audience: CampaignAudience) {
  return request<{ audience: CampaignAudience; eligible_count: number }>(
    `/admin/campaigns/audience-preview?audience=${encodeURIComponent(audience)}`
  );
}
export function createCampaign(creation_key: string, content: CampaignContent) {
  return request<Campaign>("/admin/campaigns", {
    method: "POST",
    body: JSON.stringify({ creation_key, content }),
  });
}
export function updateCampaign(id: string, version: number, content: CampaignContent) {
  return request<Campaign>(`/admin/campaigns/${encodeURIComponent(id)}`, {
    method: "PATCH",
    body: JSON.stringify({ version, content }),
  });
}
function campaignTransition(id: string, action: string, version: number, extra?: Record<string, unknown>) {
  return request<Campaign>(`/admin/campaigns/${encodeURIComponent(id)}/${action}`, {
    method: "POST",
    body: JSON.stringify({ version, ...extra }),
  });
}
export const submitCampaign = (id: string, version: number) => campaignTransition(id, "submit", version);
export const approveCampaign = (id: string, version: number) => campaignTransition(id, "approve", version);
export const pauseCampaign = (id: string, version: number) => campaignTransition(id, "pause", version);
export const resumeCampaign = (id: string, version: number) => campaignTransition(id, "resume", version);
export const cancelCampaign = (id: string, version: number) => campaignTransition(id, "cancel", version);
export const scheduleCampaign = (id: string, version: number, scheduled_for: string) =>
  campaignTransition(id, "schedule", version, { scheduled_for });
export function getCampaignStats(id: string) {
  return request<CampaignStats>(`/admin/campaigns/${encodeURIComponent(id)}/stats`);
}

/** Peer Navigators (docs/peer-navigator/PEER_NAVIGATOR_PLAN.md). No chat content is ever returned to Admins. */
export type PeerApprovalStatus = 'PENDING' | 'APPROVED' | 'REJECTED' | 'SUSPENDED';
export type PeerDecision = 'approve' | 'reject' | 'suspend' | 'reinstate';
export interface AdminPeer {
  id: string; full_name: string; email: string | null; phone_number: string; county: string;
  organization: string | null; approval_status: PeerApprovalStatus; approval_note: string | null;
  reviewed_at: string | null; created_at: string;
}
/** A Peer Navigator with activity counts (Admin Peer Directory). */
export interface AdminPeerDirectoryRow extends AdminPeer {
  requests?: number; sessions_completed?: number; sessions_upcoming?: number;
  patients_supported?: number; chat_sessions?: number; call_sessions?: number;
  messages?: number; last_session_at?: string | null;
}
export interface PeerDirectoryTotals { peers: number; approved: number; sessions_completed: number; patients_supported: number }
export async function getPeerDirectory(query: { q?: string; status?: string } & PartAsked): Promise<DirectoryPart<AdminPeerDirectoryRow, PeerDirectoryTotals>> {
  const { totals, peers } = await request<{ totals: PeerDirectoryTotals & { matching: number }; peers: AdminPeerDirectoryRow[] }>(directoryPath('/admin/peer-directory/page', query));
  return { totals, people: peers };
}
export const peerFile = directoryFile<{ q?: string; status?: string }, AdminPeerDirectoryRow>('/admin/peer-directory/page', 'peers');
/** One support session; never the topic the patient wrote or any message. */
export interface AdminPeerSession {
  request_id: string; patient_id: string; patient_name: string;
  support_type: 'CHAT' | 'CALL'; status: 'PENDING' | 'ACCEPTED' | 'DECLINED' | 'CANCELLED' | 'COMPLETED';
  start_time: string; end_time: string; requested_at: string;
  decided_at: string | null; completed_at: string | null; cancelled_at: string | null;
  messages: number; call_started_at: string | null; call_ended_at: string | null;
}
export interface AdminPeerHistory {
  sessions: AdminPeerSession[];
  status_history: {event: string; at: string; by: string | null}[];
  /** "YYYY-MM-DD"; null when never given. An older server leaves it out. Never in a list. */
  date_of_birth?: string | null;
}
/** A patient's Peer Navigator sessions for their Admin record. */
export interface AdminPatientPeerSession {
  request_id: string; peer_id: string; peer_name: string; support_type: 'CHAT' | 'CALL';
  status: 'PENDING' | 'ACCEPTED' | 'DECLINED' | 'CANCELLED' | 'COMPLETED';
  start_time: string; requested_at: string; completed_at: string | null; messages: number;
}
export async function getAdminPatientPeerSessions(patientId: string): Promise<AdminPatientPeerSession[]> {
  return request<AdminPatientPeerSession[]>(`/admin/patients/${encodeURIComponent(patientId)}/peer-sessions`);
}
/** Records in the audit log that this Admin opened a record. Best effort. */
export type AuditedRecord = 'PATIENT' | 'DOCTOR_PROFILE' | 'PEER_NAVIGATOR';
const recentViews = new Map<string, number>();
export async function recordAdminView(resourceType: AuditedRecord, resourceId: string): Promise<void> {
  if (!/^[0-9a-f-]{36}$/i.test(resourceId)) return;
  // One row per opening: skip a repeat of the same view within 5 seconds
  // (development renders effects twice).
  const key = `${resourceType}:${resourceId}`; const now = Date.now();
  if (now - (recentViews.get(key) ?? 0) < 5000) return;
  recentViews.set(key, now);
  try {
    await request<unknown>('/admin/audit/views', {method: 'POST', body: JSON.stringify({resource_type: resourceType, resource_id: resourceId})});
  } catch { /* the record still opens; the server logs request failures */ }
}
export async function getAdminPeerHistory(id: string): Promise<AdminPeerHistory> {
  return request<AdminPeerHistory>(`/admin/peers/${encodeURIComponent(id)}/history`);
}
export async function decideAdminPeer(id: string, action: PeerDecision, note?: string): Promise<unknown> {
  return request<unknown>(`/admin/peers/${encodeURIComponent(id)}/${action}`, {
    method: 'POST',
    body: JSON.stringify(note && note.trim() ? {note: note.trim()} : {}),
  });
}
/**
 * Records a download of people's details with the Admin's password, asked for
 * every single file: `steppedUp` keeps the 2-minute unlock and its dialog out
 * of it. No file may be made unless this resolves.
 */
async function recordExport(path: string, details: object, currentPassword: string): Promise<void> {
  const answer = await performRequest<{recorded?: boolean} | null>(path, {method: 'POST', body: JSON.stringify({...details, current_password: currentPassword})}, true);
  if (answer?.recorded !== true) throw new Error('The download was not recorded.');
  clearSoftReads(); // a write: the record that goes into the file is loaded after it
}
export const recordDirectoryExport = (directory: 'PATIENTS' | 'DOCTORS' | 'PEER_NAVIGATORS', rows: number, names: Names | null, currentPassword: string) =>
  recordExport('/admin/audit/exports', {directory, rows, ...(names && {names_from: names[0], names_to: names[1]})}, currentPassword);
/**
 * Writes a page that is saved as a file into the Activity Log: which page, what
 * kind of file and what it covers. No password, as no patient is in it. No file
 * may be made unless this resolves.
 */
export async function recordReportExport(report: 'PROGRAMME_RESULTS' | 'REFERRALS_BY_PEER' | 'INCIDENT_LOG', kind: 'pdf' | 'xlsx' | 'csv' | 'json', covers: ResultsQuery & {rows?: number}): Promise<void> {
  const answer = await request<{recorded?: boolean} | null>('/admin/audit/report-exports', {method: 'POST', body: JSON.stringify({report, kind: kind.toUpperCase(), ...covers})});
  if (answer?.recorded !== true) throw new Error('The download was not recorded.');
}
/** The same for one person's full record. */
export const recordPersonExport = (resourceType: 'PATIENT' | 'DOCTOR_PROFILE', resourceId: string, currentPassword: string) =>
  recordExport('/admin/audit/record-exports', {resource_type: resourceType, resource_id: resourceId}, currentPassword);
