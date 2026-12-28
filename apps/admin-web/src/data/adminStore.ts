// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Type definitions shared between the live backend sync layer (useBackendSync.ts)
// and the admin portal UI (page.tsx). This file intentionally holds no mock/seed
// data — every admin-web record comes from the real backend at runtime.

import type {OpenBooking} from '../lib/api';

export interface DoctorHistoryItem {
  key: string;
  name: string;
  registrationNumber: string;
  professionalVerificationStatus?: "PENDING" | "VERIFIED" | "REJECTED" | "REVOKED";
  phone: string;
  residence: string;
  email: string;
  /** Only while this doctor's record is open; null = never given, undefined = not loaded. */
  dateOfBirth?: string | null;
  avatar: string;
  bgColor: string;
  meta: string;
  specialty?: string;
  hospital?: string;
  experienceYears?: number;
  onDuty?: boolean;
  kpiVisits: string;
  kpiChats: string;
  encounters: {
    time: string;
    ptName: string;
    mode: string;
    badgeCls: string;
    diagnosis: string;
    rx: string;
  }[];
}

export interface PatientRecordItem {
  key: string;
  name: string;
  id: string;
  chatActive: boolean;
  avatar: string;
  bgColor: string;
  meta: string;
  cohort: string;
  labs: string;
  category: string;
  videoVisits?: number;
  chatSessions?: number;
  /** Raw fields for the redesigned People & Care pages (no clinical conditions). */
  backendId?: string;
  dateOfBirth?: string | null;
  gender?: string | null;
  consultationsCount?: number;
  lastConsultAt?: string | null;
  registeredAt?: string | null;
  userId?: string | null;
  /** Known once the record is loaded; null for a family member, who has no account. */
  accountActive?: boolean | null;
  openBookings?: number;
  /** Consultations of the account and its family that are still ahead; known once the record is loaded. */
  bookings?: OpenBooking[];
  visits?: {
    appointmentId: string;
    appointmentNumber: string;
    doctor: string;
    modality: string;
    status: string;
    outcome: string | null;
    createdAt: string | null;
  }[];
  vaultRecords?: {
    id: string;
    appointmentId: string;
    mimeType: string;
    fileSizeBytes: number;
    securityStatus: string;
    createdAt: string;
  }[];
  encounters: {
    date: string;
    doctor: string;
    spec: string;
    mode: string;
    badgeCls: string;
    diag: string;
    rx: string;
  }[];
}

export interface AppErrorLogItem {
  id: string;
  traceId: string;
  timestamp: string;
  timeFormatted: string;
  relativeTime: string;
  user: {
    id: string;
    name: string;
    ageGender: string;
    role: string;
    phone: string;
    avatar: string;
    avatarBg: string;
    device: string;
    appVersion: string;
    network: string;
    ip: string;
  };
  severity: 'INFO' | 'WARNING' | 'ERROR' | 'CRITICAL';
  subsystem: string;
  component: string;
  actionAttempted: string;
  failedPart: string;
  errorCode: string;
  errorMessage: string;
  stackTrace: string;
  /** IGNORED is kept distinct: it is closed, but never counted as resolved. */
  status: 'UNRESOLVED' | 'INVESTIGATING' | 'RESOLVED' | 'IGNORED';
  resolvedAt: string | null;
  resolutionNote: string | null;
  occurrenceCount: number;
  httpStatus: number | null;
  endpoint: string | null;
  fingerprint: string | null;
}

export interface GrievanceItem {
  id: string;
  backendId?: string;
  timestamp: string;
  timeFormatted: string;
  relativeTime: string;
  patient: {
    id: string;
    name: string;
    phone: string;
    ageGender: string;
  };
  doctor: {
    id: string;
    name: string;
    registrationNumber: string;
    specialty: string;
    hospital: string;
  };
  consultationId: string;
  consultationType: string;
  target: 'DOCTOR' | 'SYSTEM';
  category: string;
  severity: 'CRITICAL' | 'HIGH' | 'MEDIUM' | 'UNASSESSED';
  claimSummary: string;
  patientStatement: string;
  boardRemedy: string;
  telemetryEvidence: {
    callDuration: string;
    connectionStatus: string;
    rxIssued: string;
    webrtcDiagnostics?: {
      iceConnectionState: string;
      audioQuality: string;
      videoQuality: string;
      packetLossPercent: string;
      networkPingRtt: string;
      jitter: string;
      reconnectCount: number | null;
    };
    deviceInfo?: string;
    auditTimeline?: { time: string; event: string }[];
  };
  status: 'PENDING_REVIEW' | 'UNDER_INVESTIGATION' | 'WARNED' | 'DISMISSED';
  adjudication: {
    action: string;
    date: string;
    admin: string;
    notes: string;
  } | null;
}

