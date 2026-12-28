// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr, LanguageSwitch, useT } from '@/lib/i18n';
import { apiErrorMessage } from '@/lib/i18n/apiErrors';
import { dataRightsNotice } from '../lib/dataRightsOutcome';

import { GrievanceInvestigation } from '@/components/GrievanceInvestigation';
import { CampaignManager } from '@/components/campaigns/CampaignManager';
import { BlogManager } from '@/components/blogs/BlogManager';
import { TopicsPage } from '@/components/blogs/CategoryManager';
import { AdminTeamPage } from '@/components/team/AdminTeamPage';
import { ActivityLogPage } from '@/components/team/ActivityLogPage';
import { AdminProfilePage, initialsOf } from '@/components/team/AdminProfilePage';
import { getMe, getMyPhoto } from '@/lib/profileApi';
import { forgetSessionKey } from '@/lib/session-key';
import { SessionTime } from '@/components/shell/SessionTime';
import { NotificationCenter } from '@/components/shell/NotificationCenter';
import { StepUpDialog, StepUpTimer } from '@/components/shell/StepUpDialog';
import { PatientsDirectory } from '@/components/people/PatientsDirectory';
import { DirectoryPdfButton } from '@/components/people/DirectoryPdfButton';
import { ExportPasswordDialog, type ExportRequest } from '@/components/people/ExportPasswordDialog';
import { doctorsReport } from '@/lib/directoryPdf';
import { PatientRecord } from '@/components/people/PatientRecord';
import { PeerDirectory } from '@/components/people/PeerDirectory';
import { DoctorVerification } from '@/components/people/DoctorVerification';
import { birthDateText } from '@/components/people/birthDate';
import { PeerNavigators } from '@/components/people/PeerNavigators';
import { CommandCenter } from '@/components/operations/CommandCenter';
import { SlotMatrix } from '@/components/operations/SlotMatrix';
import { IncidentsPage } from '@/components/operations/IncidentsPage';
import { incidentCounts, type IncidentSummary } from '@/lib/incidentSummary';
import { AuditPage } from '@/components/operations/AuditPage';
import { GrievancesPage } from '@/components/operations/GrievancesPage';
import { DataRequestsPage } from '@/components/operations/DataRequestsPage';
import { FacilityManager } from '@/components/facilities/FacilityManager';
import { QuizManager } from '@/components/blogs/QuizManager';
import { VideoManager } from '@/components/blogs/VideoManager';
import {NavigationGuard,useAdminNavigation} from '@/components/navigation/NavigationGuard';
import { TableLabels } from '@/components/ui/TableLabels';
import { AdminSidebar, pageTrail, type AdminPageId } from '@/components/shell/AdminSidebar';
import { ChevronRight, LogOut, Menu, Search } from 'lucide-react';

import React, { useState, useEffect, useCallback, useRef } from 'react';
import { useBackendSync, type LoadState, type ModalitySplit, type SyncedList } from '@/lib/useBackendSync';
import { LoadFailed } from '@/components/ui/afya';
import { useSlotSync } from '@/lib/useSlotSync';
import { scheduleDay, scheduleLabel } from '@/lib/schedule';
import {
  clearAdminRuntime,
  verifyDoctorProfessionalRegistration,
  rejectDoctorProfessionalRegistration,
  acknowledgeSystemError,
  resolveSystemError,
  adjudicateGrievanceWarn,
  adjudicateGrievanceDismiss,
  getPatientDossier,
  getDoctorDossier,
  recordPersonExport,
  executePatientDataRights,
  executeDoctorDataRights,
  AdminOverview,
  CommandTelemetry,
  API_BASE,
  resolveConsultationRecovery,
  getCommandTelemetry,
  PendingDoctorVerification,
  AdminSlot,
  ComplianceAlert,
  toggleSlot,
} from '@/lib/api';
import {
  DoctorHistoryItem,
  PatientRecordItem,
  AppErrorLogItem,
  GrievanceItem,
} from '@/data/adminStore';


interface ToastNotice {
  id: string;
  title: string;
  message: string;
  icon: string;
  type: 'success' | 'urgent' | 'warning' | 'info';
}

export default function AdminPortalPage(){return <NavigationGuard><AdminPortalContent/></NavigationGuard>;}

function AdminPortalContent() {
  useT(); // re-render this screen when the language changes
  // Navigation State
  const [activeAdminPage, setActiveAdminPage] = useState<AdminPageId>('command');
  // The signed-in Admin's email and photo for the top-bar account pill.
  const [myEmail, setMyEmail] = useState<string | null>(null);
  const [myPhoto, setMyPhoto] = useState<string | null>(null);
  const [photoRevision, setPhotoRevision] = useState(0);
  useEffect(() => {
    let active = true;
    getMe().then(me => { if (active) setMyEmail(me.email); }).catch(() => { /* the pill keeps its generic label */ });
    return () => { active = false; };
  }, []);
  useEffect(() => {
    let active = true;
    getMyPhoto().then(photo => { if (active) setMyPhoto(photo); }).catch(() => { /* initials stay */ });
    return () => { active = false; };
  }, [photoRevision]);
  const {requestNavigation}=useAdminNavigation();
  // The menu of a phone; a wide screen always shows the sidebar.
  const [menuOpen, setMenuOpen] = useState(false);
  // A doctor opened from the directory to withdraw or reinstate; used once.
  const [verificationFocus, setVerificationFocus] = useState<string | null>(null);
  function navigateAdmin(page:AdminPageId){if(page!==activeAdminPage)requestNavigation(()=>setActiveAdminPage(page));}

  // Interactive Data Stores
  const [doctorStore, setDoctorStore] = useState<Record<string, DoctorHistoryItem>>({});
  const [patientStore, setPatientStore] = useState<Record<string, PatientRecordItem>>({});
  const [errorLogs, setErrorLogs] = useState<AppErrorLogItem[]>([]);
  const [incidentSummary, setIncidentSummary] = useState<IncidentSummary | null>(null);
  const [grievances, setGrievances] = useState<GrievanceItem[]>([]);
  // Patients' account and data requests still waiting for an answer.
  const [openDataRequests, setOpenDataRequests] = useState(0);
  const [overview, setOverview] = useState<AdminOverview | null>(null);
  const [commandTelemetry, setCommandTelemetry] = useState<CommandTelemetry | null>(null);
  const [commandNeedsReviewOnly, setCommandNeedsReviewOnly] = useState(false);
  const [recoveryResolutionBusy, setRecoveryResolutionBusy] = useState<string | null>(null);

  async function handleRecoveryResolution(sessionId: string) {
    const reason = window.prompt(tr('ui.requiredResolutionReasonAtLeast8'))?.trim();
    if (!reason || reason.length < 8) return;
    setRecoveryResolutionBusy(sessionId);
    try {
      await resolveConsultationRecovery(sessionId, 'RESOLVED_NO_SETTLEMENT', reason);
      showToast(tr('ui.recoveryRecorded'), tr('ui.theAuditedDecisionWasSavedAppointment'), '✓', 'success');
      const refreshed = await getCommandTelemetry();
      setCommandTelemetry(refreshed);
    } catch (error) {
      showToast(tr('ui.recoveryNotRecorded'), apiErrorMessage(error, tr('ui.theSessionMayAlreadyHaveA')), '⚠️', 'warning');
    } finally {
      setRecoveryResolutionBusy(null);
    }
  }
  const [verificationQueue, setVerificationQueue] = useState<PendingDoctorVerification[]>([]);
  const [modalitySplit, setModalitySplit] = useState<ModalitySplit>({ videoCount: 0, chatCount: 0 });
  const [adminSlots, setAdminSlots] = useState<AdminSlot[]>([]);
  const slotSync = useSlotSync(setAdminSlots,activeAdminPage==='slots');
  const [slotDate, setSlotDate] = useState(() => scheduleDay(new Date().toISOString()));
  const visibleSlots = adminSlots.filter(slot => !slotDate || scheduleDay(slot.start_time) === slotDate);
  const [complianceAlerts, setComplianceAlerts] = useState<ComplianceAlert[]>([]);
  const [verificationBusy, setVerificationBusy] = useState(false);
  const [slotBusy, setSlotBusy] = useState<string | null>(null);
  const [logActionBusy, setLogActionBusy] = useState<string | null>(null);
  const [dataRightsBusy, setDataRightsBusy] = useState<string | null>(null);
  const [exportRequest, setExportRequest] = useState<ExportRequest | null>(null);
  const [adjudicationBusy, setAdjudicationBusy] = useState(false);

  // Modals Active State
  const [selectedDoctorKey, setSelectedDoctorKey] = useState<string | null>(null);
  const [selectedPatientKey, setSelectedPatientKey] = useState<string | null>(null);
  const [selectedLogId, setSelectedLogId] = useState<string | null>(null);
  const [selectedGrievanceId, setSelectedGrievanceId] = useState<string | null>(null);

  // Lists and records that did not load: their pages say so instead of looking empty.
  const [failedLists, setFailedLists] = useState<Partial<Record<SyncedList, boolean>>>({});
  const [recordState, setRecordState] = useState<Record<'doctor' | 'patient', LoadState>>({ doctor: 'loading', patient: 'loading' });
  const [recordAttempt, setRecordAttempt] = useState(0);

  // Live Backend Synchronization Hook
  // Once the backend has answered at least once, its data is the source of truth —
  // including a correctly-empty result. No frontend fixture records are loaded.
  const refreshBackend = useBackendSync({
    onDoctorsUpdate: (backendDocs) => {
      setDoctorStore(backendDocs);
    },
    onPatientsUpdate: (backendPatients) => {
      setPatientStore(backendPatients);
    },
    onLogsUpdate: (backendLogs, summary) => {
      setErrorLogs(backendLogs);
      setIncidentSummary(summary);
    },
    onGrievancesUpdate: (backendGrvs) => {
      setGrievances(backendGrvs);
    },
    onOverviewUpdate: setOverview,
    onCommandTelemetryUpdate: setCommandTelemetry,
    onVerificationQueueUpdate: (doctors) => {
      setVerificationQueue(doctors);
    },
    onModalitySplitUpdate: setModalitySplit,
    onComplianceAlertsUpdate: setComplianceAlerts,
    onListState: (list, failed) => setFailedLists((prev) => (Boolean(prev[list]) === failed ? prev : { ...prev, [list]: failed })),
    onRecordState: (record, state) => setRecordState((prev) => ({ ...prev, [record]: state })),
  }, activeAdminPage, selectedDoctorKey, selectedPatientKey, recordAttempt);
  const retryLists = () => void refreshBackend();
  const openPatientRecord = (id: string) => requestNavigation(() => { setSelectedPatientKey(id); setActiveAdminPage('patients'); });
  const retryRecord = () => setRecordAttempt((n) => n + 1);

  // Filter States
  const [doctorSearchQuery, setDoctorSearchQuery] = useState('');
  const [patientSearchQuery, setPatientSearchQuery] = useState('');
  const [logQuickFilter, setLogQuickFilter] = useState<'all' | 'critical' | 'webrtc' | 'offline' | 'unresolved'>('all');
  const [logSearchQuery, setLogSearchQuery] = useState('');
  const [logSeverityFilter, setLogSeverityFilter] = useState('ALL');
  const [logSubsystemFilter, setLogSubsystemFilter] = useState('ALL');
  const [logStatusFilter, setLogStatusFilter] = useState('ALL');
  const [grievanceQuickFilter, setGrievanceQuickFilter] = useState<'all' | 'doctor' | 'system' | 'pending'>('all');
  const [grievanceSearchQuery, setGrievanceSearchQuery] = useState('');
  const [grievanceTargetFilter, setGrievanceTargetFilter] = useState('ALL');
  const [grievanceStatusFilter, setGrievanceStatusFilter] = useState('ALL');


  // Toasts
  const [toasts, setToasts] = useState<ToastNotice[]>([]);
  const toastSequence = useRef(0);

  function showToast(title: string, message: string, icon = '✓', type: 'success' | 'urgent' | 'warning' | 'info' = 'success') {
    const id = 'toast_' + ++toastSequence.current;
    setToasts((prev) => [...prev, { id, title, message, icon, type }]);
    setTimeout(() => {
      setToasts((prev) => prev.filter((t) => t.id !== id));
    }, 4000);
  }

  // Page Header Titles & Breadcrumbs
  const PAGE_METADATA: Record<AdminPageId, { title: string; breadcrumb: string }> = {
    command: { title: tr('ui.operationsLiveCommandCenter'), breadcrumb: tr('ui.liveConsultationsSpecialistAvailabilityA') },
    patients: { title: tr('ui.patientsDirectory'), breadcrumb: tr('ui.peopleCareFindPatientsAndReview') },
    verification: { title: tr('ui.doctorVerification'), breadcrumb: tr('ui.peopleCareReviewKmpdcProfessionalRegistr') },
    peers: { title: tr('ui.peerNavigators'), breadcrumb: tr('ui.peopleCareApprovePeerNavigatorsFrom') },
    peerDirectory: { title: tr('ui.peerDirectory'), breadcrumb: tr('ui.peopleCarePeerNavigatorsAndThe') },
    slots: { title: tr('ui.slotMatrixLocks'), breadcrumb: tr('ui.operationsSafetyDoctorScheduleSlotsBlock') },
    logs: { title: 'App Errors & Incidents', breadcrumb: 'Operations & Safety · Track, triage and resolve platform incidents' },
    grievances: { title: tr('ui.consultationGrievances'), breadcrumb: tr('ui.operationsSafetyComplaintsAdjudicationAn') },
    dataRequests: { title: tr('dataRequests.title'), breadcrumb: tr('dataRequests.breadcrumb') },
    compliance: { title: tr('ui.rxQAAudit'), breadcrumb: tr('ui.operationsSafetyPrescriptionAndDoctorAns') },
    blogs: { title: tr('ui.articles'), breadcrumb: tr('ui.contentHealthArticlesByTopic') },
    videos: { title: tr('ui.videos'), breadcrumb: tr('ui.contentYoutubeVideosForThePatient') },
    quizzes: { title: tr('ui.quizzes'), breadcrumb: tr('ui.contentStandaloneQuizzesForThePatient') },
    topics: { title: tr('ui.topicsCategories'), breadcrumb: tr('ui.contentLinkArticleCategoriesToPatient') },
    team: { title: tr('ui.adminsInvitations'), breadcrumb: tr('ui.adminTeamInviteAndManageAdmins') },
    activity: { title: tr('ui.activityLog'), breadcrumb: tr('ui.adminTeamWhoDidWhatAnd') },
    facilities: { title: tr('ui.facilities'), breadcrumb: tr('ui.contentHealthFacilitiesServicesAndOpenin') },
    campaigns: { title: tr('ui.campaigns'), breadcrumb: tr('ui.pushNotificationCampaignsForPatientsAnd') },
    doctors: { title: tr('ui.doctorsDirectory'), breadcrumb: tr('ui.peopleCareDoctorsDirectory') },
    profile: { title: tr('profile.title'), breadcrumb: tr('profile.subtitle') },
  };

  // Real client-side export of the currently-loaded incident feed.
  function handleExportLogs() {
    if (errorLogs.length === 0) {
      showToast(tr('ui.nothingToExport'), 'There are no incidents currently loaded to export.', 'ℹ️', 'info');
      return;
    }
    const blob = new Blob([JSON.stringify(errorLogs, null, 2)], { type: 'application/json' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `hellodoctor-incident-logs-${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-')}.json`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    URL.revokeObjectURL(url);
    showToast(tr('extra.logsExportedTitle'), tr('extra.logsExportedBody', { count: errorLogs.length }), '📥', 'success');
  }

  // 2. Professional registration Approval — of exactly the application on screen (`id`), never
  // of another one in the queue. Resolves true once the server accepted the decision.
  async function handleVerificationAction(action: 'approve' | 'reject', id: string): Promise<boolean> {
    if (verificationBusy) return false;
    const candidate = verificationQueue.find((d) => d.id === id);
    if (!candidate) {
      showToast(tr('ui.applicationNoLongerWaiting'), tr('ui.anotherAdminMayHaveDecided'), 'ℹ️', 'info');
      return false;
    }

    setVerificationBusy(true);
    try {
      if (action === 'approve') {
        try {
          await verifyDoctorProfessionalRegistration(candidate.id, `${candidate.license_number} approved by admin`);
          showToast(`${candidate.full_name} Approved ✓`, `${candidate.license_number} credentialed by the backend.`, '✓', 'success');
          await refreshBackend();
          return true;
        } catch (e) {
          showToast(tr('ui.approvalFailed'), tr('ui.theBackendDidNotVerifyThis'), '⚠️', 'warning');
          console.warn('Professional registration verify API notice:', e);
        }
      } else {
        try {
          await rejectDoctorProfessionalRegistration(candidate.id, 'Application declined by admin');
          showToast(tr('ui.applicationDeclined'), `${candidate.full_name}'s application was rejected.`, '✕', 'warning');
          await refreshBackend();
          return true;
        } catch (e) {
          showToast(tr('ui.rejectionFailed'), tr('ui.theBackendDidNotRejectThis'), '⚠️', 'warning');
          console.warn('Professional registration reject API notice:', e);
        }
      }
      return false;
    } finally {
      setVerificationBusy(false);
    }
  }

  // Slot availability (Available <-> Blocked) against the real backend. Guarded
  // while a mutation is pending, so duplicate clicks cannot submit stale intent.
  async function handleToggleSlot(slotId: string, action: "BLOCK" | "UNBLOCK") {
    if (slotBusy) return;
    setSlotBusy(slotId);
    try {
      const result = await toggleSlot(slotId, action);
      setAdminSlots(rows => rows.map(slot => slot.id === result.slot_id ? { ...slot, status: result.status } : slot));
      await slotSync.refresh();
    } catch (e) {
      showToast(tr('ui.slotUpdateFailed'), tr('ui.theBackendDidNotToggleThis'), '⚠️', 'warning');
      console.warn('Slot toggle API notice:', e);
    } finally {
      setSlotBusy(null);
    }
  }

  // 4. Grievance Adjudication
  // The draft belongs to the grievance it was typed for: opening another
  // grievance starts with empty notes (bug audit AW-3: notes used to carry
  // over and could be recorded in the wrong grievance's decision).
  const [adjudicationDraft, setAdjudicationDraft] = useState<{ grievanceId: string | null; text: string }>({ grievanceId: null, text: '' });
  const adjudicationNotes = adjudicationDraft.grievanceId === selectedGrievanceId ? adjudicationDraft.text : '';
  const setAdjudicationNotes = (text: string) => setAdjudicationDraft({ grievanceId: selectedGrievanceId, text });
  async function handleAdjudicateGrievance(grvId: string, action: 'WARN' | 'RESOLVE') {
    if (adjudicationBusy || adjudicationNotes.trim().length < 8) return;
    setAdjudicationBusy(true);
    try {
      if (action === 'WARN') {
        await adjudicateGrievanceWarn(grvId, adjudicationNotes.trim());
      } else {
        await adjudicateGrievanceDismiss(grvId, adjudicationNotes.trim());
      }
      setAdjudicationNotes('');
      await refreshBackend();
      showToast(tr('ui2.decisionRecorded'), tr('ui2.theBackendConfirmedTheDecision'), '✓', 'success');
    } catch (error) {
      showToast(tr('ui.decisionNotConfirmed'), apiErrorMessage(error, tr('ui.retryAfterCheckingTheServerState')), '!', 'warning');
    } finally {
      setAdjudicationBusy(false);
    }
  }

  // Data Protection Act 2019 (Kenya) rights: export needs the Admin's
  // password every time (the server records it before the record is loaded);
  // erase requires a typed reason and confirmation since the backend may
  // perform a true, irreversible delete when there is no retained history.
  function downloadJson(filenamePrefix: string, data: unknown) {
    const blob = new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `${filenamePrefix}-${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-')}.json`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    URL.revokeObjectURL(url);
  }

  // The person is fixed when the button is pressed, whatever is opened meanwhile.
  function askForExport(type: 'PATIENT' | 'DOCTOR_PROFILE', id: string, name: string, save: () => Promise<void>) {
    if (dataRightsBusy || exportRequest) return;
    setExportRequest({
      title: tr('ui2.exportDataJson2'), what: tr('directoryPdf.onePerson', { name }), action: tr('ui2.exportDataJson2'), busyAction: tr('ui2.working'),
      authorize: (password) => recordPersonExport(type, id, password), save,
    });
  }

  const handleExportPatientData = (patientId: string, name: string) => askForExport('PATIENT', patientId, name, async () => {
    downloadJson(`hellodoctor-patient-${patientId.slice(0, 8)}-export`, await getPatientDossier(patientId));
    showToast(tr('ui.patientDataExported'), tr('ui.fullRecordDownloadedAsJson'), '📥', 'success');
  });

  const handleExportDoctorData = (doctorId: string, name: string) => askForExport('DOCTOR_PROFILE', doctorId, name, async () => {
    downloadJson(`hellodoctor-doctor-${doctorId.slice(0, 8)}-export`, await getDoctorDossier(doctorId));
    showToast(tr('ui.doctorDataExported'), tr('ui.fullRecordDownloadedAsJson'), '📥', 'success');
  });

  function handleErasePatientData(patientId: string, displayName: string) {
    if (dataRightsBusy || exportRequest) return;
    const reason = window.prompt(
      tr('tpl.erasePatientPrompt', { name: displayName })
    );
    if (!reason || !reason.trim()) return;
    const trimmed = reason.trim();
    if (trimmed.length < 8 || trimmed.length > 300) {
      showToast(tr('ui.invalidReason'), tr('ui.justificationMustBe8300Characters'), '⚠️', 'warning');
      return;
    }
    // The password is asked for every time (product owner, 2026-12-28).
    let result: Awaited<ReturnType<typeof executePatientDataRights>>;
    setExportRequest({
      title: tr('dataRequests.eraseTitle'), what: tr('tpl.eraseConfirm', { name: displayName }), action: tr('dataRequests.eraseTitle'), busyAction: tr('ui2.working'),
      erase: { care: tr('dataRequests.passwordNote'), failed: tr('dataRequests.eraseFailed') },
      authorize: async (password) => { result = await executePatientDataRights(patientId, trimmed, password); },
      save: async () => {
        const refreshed = await refreshBackend().catch(() => false);
        setSelectedPatientKey(null);
        const notice = dataRightsNotice(result, 'Patient', refreshed);
        showToast(notice.title, notice.message, notice.icon, notice.level);
      },
    });
  }

  async function handleEraseDoctorData(doctorId: string, displayName: string) {
    if (dataRightsBusy) return;
    const reason = window.prompt(
      tr('tpl.eraseDoctorPrompt', { name: displayName })
    );
    if (!reason || !reason.trim()) return;
    const trimmed = reason.trim();
    if (trimmed.length < 8 || trimmed.length > 300) {
      showToast(tr('ui.invalidReason'), tr('ui.justificationMustBe8300Characters'), '⚠️', 'warning');
      return;
    }
    if (!window.confirm(tr('tpl.eraseConfirm', { name: displayName }))) return;
    setDataRightsBusy(doctorId);
    try {
      const result = await executeDoctorDataRights(doctorId, trimmed);
      const refreshed = await refreshBackend().catch(() => false);
      setSelectedDoctorKey(null);
      const notice = dataRightsNotice(result, 'Doctor', refreshed);
      showToast(notice.title, notice.message, notice.icon, notice.level);
    } catch (error) {
      showToast(tr('ui.requestFailed'), apiErrorMessage(error, tr('ui.theBackendRejectedThisRequest')), '⚠️', 'warning');
    } finally {
      setDataRightsBusy(null);
    }
  }

  // System-error lifecycle actions — real backend calls against
  // `/admin/system-errors/:id/{acknowledge,resolve}`, then refetch, instead
  // of a client-only status flip. There is no "reopen" capability on the
  // backend, so a RESOLVED incident has no corresponding undo here either.
  async function handleAcknowledgeLog(logId: string) {
    if (logActionBusy) return;
    setLogActionBusy(logId);
    try {
      await acknowledgeSystemError(logId);
      await refreshBackend();
      showToast(tr('extra.incidentAcknowledgedTitle'), tr('extra.incidentAcknowledgedBody'), '🔍', 'info');
    } catch (e) {
      showToast(tr('ui.updateFailed'), apiErrorMessage(e, 'The backend did not accept this change.'), '⚠️', 'warning');
    } finally {
      setLogActionBusy(null);
    }
  }

  async function handleResolveLog(logId: string) {
    if (logActionBusy) return;
    setLogActionBusy(logId);
    try {
      await resolveSystemError(logId, 'Administrative resolution requested by the authenticated Admin account.');
      await refreshBackend();
      showToast(tr('extra.incidentResolvedTitle'), tr('extra.incidentResolvedBody'), '✓', 'success');
    } catch (e) {
      showToast(tr('ui.updateFailed'), apiErrorMessage(e, 'The backend did not accept this change.'), '⚠️', 'warning');
    } finally {
      setLogActionBusy(null);
    }
  }

  // Counters
  // Badges show actionable incidents only (unresolved ERROR/CRITICAL, whole
  // table, IGNORED excluded): see lib/incidentSummary.ts.
  const unresolvedLogsCount = incidentCounts(incidentSummary, errorLogs).actionable;
  const pendingGrievancesCount = grievances.filter((g) => g.status === 'PENDING_REVIEW' || g.status === 'UNDER_INVESTIGATION').length;
  const operationsWaiting = unresolvedLogsCount + pendingGrievancesCount + openDataRequests;

  // Filtered lists
  const filteredDoctors = Object.values(doctorStore).filter((doc) => {
    const text = (doc.name + ' ' + doc.registrationNumber + ' ' + doc.meta).toLowerCase();
    const matchesSearch = !doctorSearchQuery || text.includes(doctorSearchQuery.toLowerCase());
    return matchesSearch;
  });


  const filteredLogs = errorLogs.filter((log) => {
    if (logQuickFilter === 'critical' && log.severity !== 'CRITICAL') return false;
    if (logQuickFilter === 'webrtc' && log.subsystem !== 'AGORA_RTC') return false;
    if (logQuickFilter === 'offline' && log.subsystem !== 'SYNC_OFFLINE_CACHE') return false;
    if (logQuickFilter === 'unresolved' && (log.status === 'RESOLVED' || log.status === 'IGNORED')) return false;

    if (logSeverityFilter !== 'ALL' && log.severity !== logSeverityFilter) return false;
    if (logSubsystemFilter !== 'ALL' && log.subsystem !== logSubsystemFilter) return false;
    if (logStatusFilter !== 'ALL' && log.status !== logStatusFilter) return false;

    if (logSearchQuery) {
      const q = logSearchQuery.toLowerCase();
      const text = (log.user.name + ' ' + log.traceId + ' ' + log.errorMessage + ' ' + log.subsystem + ' ' + log.errorCode).toLowerCase();
      if (!text.includes(q)) return false;
    }
    return true;
  });

  const filteredGrievances = grievances.filter((grv) => {
    if (grievanceQuickFilter === 'doctor' && grv.target !== 'DOCTOR') return false;
    if (grievanceQuickFilter === 'system' && grv.target !== 'SYSTEM') return false;
    if (grievanceQuickFilter === 'pending' && !(grv.status === 'PENDING_REVIEW' || grv.status === 'UNDER_INVESTIGATION')) return false;

    if (grievanceTargetFilter !== 'ALL' && grv.target !== grievanceTargetFilter) return false;
    if (grievanceStatusFilter !== 'ALL' && grv.status !== grievanceStatusFilter) return false;

    if (grievanceSearchQuery) {
      const q = grievanceSearchQuery.toLowerCase();
      const text = (grv.id + ' ' + grv.patient.name + ' ' + grv.doctor.name + ' ' + grv.category + ' ' + grv.patientStatement).toLowerCase();
      if (!text.includes(q)) return false;
    }
    return true;
  });

  // Selected Modal Objects
  const selectedDocObj = selectedDoctorKey ? doctorStore[selectedDoctorKey] || doctorStore.sabrina : null;
  const selectedPatObj = selectedPatientKey ? patientStore[selectedPatientKey] || patientStore.sarah : null;
  const selectedLogObj = selectedLogId ? errorLogs.find((l) => l.id === selectedLogId) : null;
  const selectedGrvObj = selectedGrievanceId ? grievances.find((g) => g.id === selectedGrievanceId) : null;

  return (
    <div id="adminPortalShell" className="admin-portal-shell">
      {/* Toast Overlay */}
      <div id="adminToastContainer" className="app-toast-container" style={{ position: 'fixed', top: '70px', right: '24px', left: 'auto', width: '360px', zIndex: 9999 }}>
        {toasts.map((t) => (
          <div
            key={t.id}
            style={{
              background: 'var(--afya-sidebar-top)',
              color: '#FFFFFF',
              borderRadius: '12px',
              padding: '12px 16px',
              marginBottom: '10px',
              boxShadow: '0 10px 25px -5px rgba(0,0,0,0.3)',
              display: 'flex',
              alignItems: 'center',
              gap: '12px',
              animation: 'fadeIn 0.2s ease',
            }}
          >
            <div style={{ fontSize: '18px' }}>{t.icon}</div>
            <div style={{ flex: 1 }}>
              <div style={{ fontWeight: 800, fontSize: '13px', color: '#9BEBC8' }}>{t.title}</div>
              <div style={{ fontSize: '12px', color: '#D7EAE3', marginTop: '2px' }}>{t.message}</div>
            </div>
          </div>
        ))}
      </div>

      <StepUpDialog /><StepUpTimer /><SessionTime />
      <AdminSidebar
        active={activeAdminPage}
        onNavigate={(page) => { setMenuOpen(false); navigateAdmin(page); }}
        menuOpen={menuOpen}
        onCloseMenu={() => setMenuOpen(false)}
        footer={<LanguageSwitch />}
        badges={{
          verification: verificationQueue.length > 0 ? { label: String(verificationQueue.length), tone: 'blue' } : undefined,
          logs: unresolvedLogsCount > 0 ? { label: tr('ui4.newCount', { count: unresolvedLogsCount }), tone: 'red' } : undefined,
          grievances: pendingGrievancesCount > 0 ? { label: `${pendingGrievancesCount} open`, tone: 'red' } : undefined,
          dataRequests: openDataRequests > 0 ? { label: String(openDataRequests), tone: 'red' } : undefined,
        }}
        groupBadges={{
          people: verificationQueue.length > 0 ? { label: String(verificationQueue.length), tone: 'blue' } : undefined,
          operations: operationsWaiting > 0 ? { label: String(operationsWaiting), tone: 'red' } : undefined,
        }}
      />

      {/* Main Wrapper (Topbar + Content Area) */}
      <div className="admin-main-wrapper" id="adminMain">
        <TableLabels />
        <header className="admin-topbar">
          <button type="button" className="admin-top-icon-btn admin-menu-button" aria-label={tr('common.openMenu')} aria-expanded={menuOpen} aria-controls="adminMenu" onClick={() => setMenuOpen(true)}>
            <Menu size={20} aria-hidden />
            {verificationQueue.length + operationsWaiting > 0 && <span className="badge-dot" />}
          </button>
          <nav className="admin-topbar-left admin-trail" aria-label={tr('ui.breadcrumb')}>
            {pageTrail(activeAdminPage).slice(0, -1).map(part => (
              <span key={part} className="admin-trail-part">{part}<ChevronRight size={14} aria-hidden /></span>
            ))}
            <h1 className="admin-page-title" id="adminPageHeaderTitle" title={PAGE_METADATA[activeAdminPage].breadcrumb}>
              {pageTrail(activeAdminPage).at(-1) ?? PAGE_METADATA[activeAdminPage].title}
            </h1>
          </nav>

          <div className="admin-topbar-right">
            <div className="admin-search-box">
              <Search size={16} color="var(--afya-faint)" aria-hidden />
              <input
                type="text"
                id="adminGlobalSearchInput"
                aria-label={tr('ui.searchDoctorsPatientsAndIncidents')}
                maxLength={150}
                placeholder={tr('ui.searchDoctorsPatientsIncidents')}
                onChange={(e) => {
                  const val = e.target.value;
                  setDoctorSearchQuery(val);
                  setPatientSearchQuery(val);
                  setLogSearchQuery(val);
                }}
              />
            </div>

            <LanguageSwitch />

            <NotificationCenter pendingApplications={verificationQueue.length} openDataRequests={openDataRequests} onDataRequests={setOpenDataRequests} onOpen={(page) => navigateAdmin(page)} />

            <button
              type="button"
              className="admin-user-pill"
              title={tr('profile.open')}
              aria-label={tr('profile.open')}
              aria-current={activeAdminPage === 'profile' ? 'page' : undefined}
              onClick={() => navigateAdmin('profile')}
            >
              <div className="admin-avatar" aria-hidden>
                {/* eslint-disable-next-line @next/next/no-img-element -- a same-origin data: URL */}
                {myPhoto ? <img src={myPhoto} alt="" /> : initialsOf(myEmail)}
              </div>
              <div style={{ display: 'flex', flexDirection: 'column', minWidth: 0 }}>
                <span className="admin-user-name">{myEmail ?? tr('ui.adminAccount')}</span>
                <span className="admin-user-role">{tr('ui.administrator')}</span>
              </div>
            </button>

            <button
              type="button"
              className="admin-top-icon-btn"
              title={tr('ui.signOut')}
              aria-label={tr('ui.signOut')}
              onClick={() => requestNavigation(async () => {
                try {
                  clearAdminRuntime();
                  // Without its key this browser is signed out, also when it is offline.
                  await forgetSessionKey();
                  const result = await fetch('/api/logout', { method: 'POST' });
                  if (!result.ok) window.alert(tr('ui.signedOutLocallyServerRevocationCould'));
                } catch { window.alert(tr('ui.unableToReachTheServerServer')); }
                // A full document navigation discards the authenticated runtime.
                window.location.assign(new URL('/login', window.location.origin).href);
              })}
            >
              <LogOut size={18} aria-hidden />
            </button>
          </div>
        </header>

        {/* Scrollable Canvas Area */}
        <main className="admin-content-area">

          {/* DOCTORS DIRECTORY */}
          {activeAdminPage === 'doctors' && (
            <div className="admin-page-view active" id="adminPage_doctors">
              <div className="afya-page-head">
                <div>
                  <h2>{tr('ui.doctorsDirectory')}</h2>
                  <p>{tr('ui.doctorsDirectorySubtitle')}</p>
                </div>
                <DirectoryPdfButton count={filteredDoctors.length} madeBy={myEmail} report={() => doctorsReport(filteredDoctors, [[tr('common.search'), doctorSearchQuery]])} />
              </div>
              <div className="admin-card">
                <div className="admin-card-header" style={{ flexWrap: 'wrap', gap: '12px', alignItems: 'center' }}>
                  <div>
                    <div className="admin-card-title">{tr('ui.doctors')}</div>
                    <div className="admin-card-subtitle">{tr('mix.allCount', { count: Object.keys(doctorStore).length })}</div>
                  </div>
                  <div style={{ position: 'relative', minWidth: '240px', maxWidth: '320px' }}>
                    <input
                      type="text"
                      maxLength={150}
                      aria-label={tr('ui.searchDoctorProfessionalRegistrationSpec')}
                      placeholder={tr('ui.searchDoctorProfessionalRegistrationSpec')}
                      value={doctorSearchQuery}
                      onChange={(e) => setDoctorSearchQuery(e.target.value)}
                      style={{ width: '100%', padding: '7px 12px', border: '1px solid #CBD5E1', borderRadius: '8px', fontSize: '11.5px', background: '#fff', outline: 'none' }}
                    />
                  </div>
                </div>
                {failedLists.doctors && <LoadFailed onRetry={retryLists}>{tr('ui.doctorsCouldNotBeLoaded')}</LoadFailed>}
                <div style={{ overflowX: 'auto' }}>
                  <table className="admin-table">
                    <thead>
                      <tr>
                        <th>{tr('ui.doctor')}</th>
                        <th>{tr('ui.kmpdcReg')}</th>
                        <th>{tr('ui.videoVisits')}</th>
                        <th>{tr('ui.chatSessions')}</th>
                        <th>{tr('ui.actions')}</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredDoctors.map((doc) => (
                        <tr key={doc.key} className="admin-clickable-row" onClick={() => setSelectedDoctorKey(doc.key)}>
                          <td>
                            <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
                              <div style={{ width: '34px', height: '34px', borderRadius: '50%', background: doc.bgColor + '20', color: doc.bgColor, display: 'grid', placeItems: 'center', fontWeight: 800, fontSize: '12px', flexShrink: 0 }}>
                                {doc.avatar}
                              </div>
                              <div>
                                <strong style={{ color: '#0F172A', fontSize: '13px' }}>{doc.name}</strong>
                                <div style={{ fontSize: '10.5px', color: '#64748B' }}>{doc.meta.split('•')[0]} • {doc.residence.split('(')[0]}</div>
                                <div style={{ fontSize: '11px', color: 'var(--afya-muted)', marginTop: '1px' }}>{doc.phone}</div>
                              </div>
                            </div>
                          </td>
                          <td><span className="badge badge-slate" style={{ fontWeight: 750 }}>{doc.registrationNumber}</span><div>{doc.professionalVerificationStatus}</div></td>
                          <td><b>{doc.kpiVisits}</b></td>
                          <td>{doc.kpiChats}</td>
                          <td>
                            <button className="admin-btn-sec" onClick={(e) => { e.stopPropagation(); setSelectedDoctorKey(doc.key); }}>
                              {tr('ui.viewHistory')}
                            </button>
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>
            </div>
          )}
          {/* PAGE 2: OPERATIONS & LIVE COMMAND CENTER — Operations board, panel 1 */}
          {activeAdminPage === 'command' && (
            <div className="admin-page-view active" id="adminPage_command">
              <CommandCenter telemetry={commandTelemetry} overview={overview} needsReviewOnly={commandNeedsReviewOnly} setNeedsReviewOnly={setCommandNeedsReviewOnly} busyId={recoveryResolutionBusy} onRecordDecision={(id) => void handleRecoveryResolution(id)} apiBase={API_BASE} />
            </div>
          )}

          {/* PAGE 3: SLOT MATRIX & LOCKS — Operations board, panel 2 */}
          {activeAdminPage === 'slots' && (
            <div className="admin-page-view active" id="adminPage_slots">
              <SlotMatrix slots={visibleSlots} date={slotDate} setDate={setSlotDate} loading={slotSync.loading} error={slotSync.error ?? null} updatedAt={slotSync.updatedAt ?? null} busyId={slotBusy} onRefresh={() => void slotSync.refresh()} onToggle={(id, action) => void handleToggleSlot(id, action)} />
            </div>
          )}

          {/* PAGE 4: PATIENTS DIRECTORY — People & Care board, panels 1 and 2 */}
          {activeAdminPage === 'patients' && (
            <div className="admin-page-view active" id="adminPage_patients">
              {selectedPatientKey && selectedPatObj ? (
                <PatientRecord
                  patient={selectedPatObj}
                  onBack={() => setSelectedPatientKey(null)}
                  onExport={() => handleExportPatientData(selectedPatientKey, selectedPatObj.name)}
                  onErase={() => handleErasePatientData(selectedPatientKey, selectedPatObj.name || 'this patient')}
                  busy={dataRightsBusy === selectedPatientKey}
                  load={recordState.patient}
                  onRetry={retryRecord}
                />
              ) : (
                <PatientsDirectory patients={Object.values(patientStore)} onOpen={setSelectedPatientKey} topSearch={patientSearchQuery} madeBy={myEmail} failed={failedLists.patients} onRetry={retryLists} />
              )}
            </div>
          )}

          {/* PAGE 5: DOCTOR VERIFICATION — People & Care board, panels 3 to 5 */}
          {activeAdminPage === 'verification' && (
            <div className="admin-page-view active" id="adminPage_verification">
              <DoctorVerification queue={verificationQueue} busy={verificationBusy} failed={failedLists.verification} onRetry={retryLists} onDecide={handleVerificationAction} focusId={verificationFocus} onFocused={() => setVerificationFocus(null)} onStandingChanged={retryLists} onOpenPatient={openPatientRecord} />
            </div>
          )}

          {/* PAGE 6: RX & Q&A AUDIT — Operations board, panel 5 */}
          {activeAdminPage === 'compliance' && (
            <div className="admin-page-view active" id="adminPage_compliance">
              <AuditPage alerts={complianceAlerts} />
            </div>
          )}

          {/* PAGE 7: APP ERRORS & INCIDENTS — Operations board, panel 3 */}
          {activeAdminPage === 'logs' && (
            <div className="admin-page-view active" id="adminPage_logs">
              <IncidentsPage
                logs={errorLogs}
                summary={incidentSummary}
                filtered={filteredLogs}
                search={logSearchQuery} setSearch={setLogSearchQuery}
                severity={logSeverityFilter} setSeverity={setLogSeverityFilter}
                subsystem={logSubsystemFilter} setSubsystem={setLogSubsystemFilter}
                status={logStatusFilter} setStatus={(v) => { setLogQuickFilter('all'); setLogStatusFilter(v); }}
                busyId={logActionBusy}
                onInspect={setSelectedLogId}
                onResolve={(id) => void handleResolveLog(id)}
                onExport={handleExportLogs}
                onRefresh={() => { void refreshBackend().then(ok => ok
                  ? showToast(tr('extra.incidentsRefreshedTitle'), tr('extra.incidentsRefreshedBody'), '🔄', 'info')
                  : showToast(tr('extra.refreshFailedTitle'), tr('extra.refreshFailedBody'), '⚠️', 'warning')); }}
              />
            </div>
          )}

          {/* PAGE 8: CONSULTATION GRIEVANCES — Operations board, panel 4 (with appeals) */}
          {activeAdminPage === 'grievances' && (
            <div className="admin-page-view active" id="adminPage_grievances">
              <GrievancesPage failed={failedLists.grievances} onRetry={retryLists} grievances={grievances} onOpen={setSelectedGrievanceId} onChanged={async () => { await refreshBackend(); }} />
            </div>
          )}

          {/* PAGE: ACCOUNT & DATA REQUESTS from the Patient app */}
          {activeAdminPage === 'dataRequests' && (
            <div className="admin-page-view active" id="adminPage_dataRequests">
              <DataRequestsPage onOpenPatient={openPatientRecord} onOpenCount={setOpenDataRequests} />
            </div>
          )}

          {/* PAGE: ADMIN CAMPAIGN MANAGER */}
          {activeAdminPage === 'blogs' && <div className="admin-page-view active" id="adminPage_blogs"><BlogManager /></div>}
          {activeAdminPage === 'facilities' && <div className="admin-page-view active" id="adminPage_facilities"><FacilityManager /></div>}
          {activeAdminPage === 'quizzes' && <div className="admin-page-view active" id="adminPage_quizzes"><QuizManager /></div>}
          {activeAdminPage === 'videos' && <div className="admin-page-view active" id="adminPage_videos"><VideoManager /></div>}
          {activeAdminPage === 'topics' && <div className="admin-page-view active" id="adminPage_topics"><TopicsPage /></div>}
          {activeAdminPage === 'team' && <div className="admin-page-view active" id="adminPage_team"><AdminTeamPage /></div>}
          {activeAdminPage === 'peers' && <div className="admin-page-view active" id="adminPage_peers"><PeerNavigators /></div>}
          {activeAdminPage === 'peerDirectory' && <div className="admin-page-view active" id="adminPage_peerDirectory"><PeerDirectory madeBy={myEmail} onOpenPatient={openPatientRecord} /></div>}
          {activeAdminPage === 'activity' && <div className="admin-page-view active" id="adminPage_activity"><ActivityLogPage /></div>}
          {activeAdminPage === 'profile' && <div className="admin-page-view active" id="adminPage_profile"><AdminProfilePage email={myEmail} photo={myPhoto} onPhotoChanged={() => setPhotoRevision(v => v + 1)} /></div>}
          {activeAdminPage === 'campaigns' && (
            <div className="admin-page-view active" id="adminPage_campaigns">
              <CampaignManager />
            </div>
          )}

        </main>
      </div>

      {/* ── MODAL 1: DOCTOR HISTORY & FINANCIAL DOSSIER ── */}
      {selectedDocObj && (
        <div className="admin-modal-backdrop" id="adminDoctorHistoryModal" style={{ display: 'flex' }} onClick={(e) => { if (e.target === e.currentTarget) setSelectedDoctorKey(null); }}>
          <div className="admin-modal-card">
            <div style={{ background: 'linear-gradient(90deg, var(--afya-sidebar-top), #0b6b55)', color: '#fff', padding: '18px 22px', display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: '12px' }}>
                <div style={{ width: '48px', height: '48px', borderRadius: '50%', background: selectedDocObj.bgColor, color: '#fff', display: 'grid', placeItems: 'center', fontWeight: 800, fontSize: '16px', flexShrink: 0 }}>
                  {selectedDocObj.avatar}
                </div>
                <div>
                  <div style={{ display: 'flex', alignItems: 'center', gap: '8px', flexWrap: 'wrap' }}>
                    <span style={{ fontSize: '16.5px', fontWeight: 800, color: '#FFFFFF' }}>{selectedDocObj.name}</span>
                    <span className="badge badge-green">{selectedDocObj.registrationNumber}</span>
                    {/* Real verification status only (bug audit AW-4: every doctor used to say verified). */}
                    {selectedDocObj.professionalVerificationStatus === 'VERIFIED' && <>
                      <span className="badge badge-blue">{tr('ui.verifiedSpecialist')}</span>
                      <span className="badge" style={{ background: 'rgba(255,255,255,0.12)', color: '#E2E8F0', fontSize: '10px' }}>{tr('ui.activePractitioner')}</span>
                    </>}
                    {selectedDocObj.professionalVerificationStatus === 'PENDING' && <span className="badge badge-amber">{tr('ui.pendingReview')}</span>}
                    {selectedDocObj.professionalVerificationStatus === 'REJECTED' && <span className="badge badge-rose">{tr('ui.rejected')}</span>}
                    {selectedDocObj.professionalVerificationStatus === 'REVOKED' && <span className="badge badge-rose">{tr('withdrawal.status')}</span>}
                  </div>
                  <div style={{ fontSize: '11.5px', color: '#CFE6DC', marginTop: '2px' }}>{selectedDocObj.meta}</div>
                  <div style={{ display: 'flex', alignItems: 'center', gap: '14px', marginTop: '6px', fontSize: '11px', flexWrap: 'wrap' }}>
                    <span style={{ display: 'inline-flex', alignItems: 'center', gap: '4px', color: '#CFE6DC' }}>
                      <span>{tr('ui.phone')}</span> <b style={{ color: '#FFFFFF', fontFamily: 'monospace' }}>{selectedDocObj.phone}</b>
                    </span>
                    <span style={{ color: '#CFE6DC' }}>•</span>
                    <span style={{ display: 'inline-flex', alignItems: 'center', gap: '4px', color: '#CFE6DC' }}>
                      <span>{tr('ui.residence')}</span> <b style={{ color: '#FFFFFF' }}>{selectedDocObj.residence}</b>
                    </span>
                    <span style={{ color: '#CFE6DC' }}>•</span>
                    <span style={{ display: 'inline-flex', alignItems: 'center', gap: '4px', color: '#CFE6DC' }}>
                      <span>{tr('ui.email')}</span> <b style={{ color: '#E2E8F0' }}>{selectedDocObj.email}</b>
                    </span>
                    <span style={{ color: '#CFE6DC' }}>•</span>
                    <span style={{ display: 'inline-flex', alignItems: 'center', gap: '4px', color: '#CFE6DC' }}>
                      <span>{tr('ui.dateOfBirth')}:</span> <b style={{ color: '#FFFFFF' }}>{birthDateText(selectedDocObj.dateOfBirth)}</b>
                    </span>
                  </div>
                </div>
              </div>
              <button aria-label={tr('common.close')} onClick={() => setSelectedDoctorKey(null)} style={{ background: 'transparent', border: 'none', color: '#CFE6DC', fontSize: '20px', cursor: 'pointer' }}>✕</button>
            </div>

            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(2, 1fr)', gap: '1px', background: '#E2E8F0', borderBottom: '1px solid #E2E8F0' }}>
              <div style={{ background: '#fff', padding: '12px 16px', textAlign: 'center' }}>
                <div style={{ fontSize: '10.5px', color: '#64748B' }}>{tr('ui.lifetimeConsultations')}</div>
                <div style={{ fontSize: '18px', fontWeight: 800, color: '#0F172A', marginTop: '2px' }}>{selectedDocObj.kpiVisits}</div>
              </div>
              <div style={{ background: '#fff', padding: '12px 16px', textAlign: 'center' }}>
                <div style={{ fontSize: '10.5px', color: '#64748B' }}>{tr('ui.n24hChatSessions')}</div>
                <div style={{ fontSize: '18px', fontWeight: 800, color: '#2563EB', marginTop: '2px' }}>{selectedDocObj.kpiChats}</div>
              </div>
            </div>

            <div style={{ padding: '18px 22px', overflowY: 'auto', flex: 1 }}>
              {recordState.doctor === 'failed' && <LoadFailed onRetry={retryRecord}>{tr('ui.recordCouldNotBeLoaded')}</LoadFailed>}
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '12px' }}>
                <strong style={{ fontSize: '13.5px', color: '#0F172A' }}>{tr('ui.recentConsultationEncountersIssuedPrescr')}</strong>
                <span style={{ fontSize: '11px', color: '#64748B' }}>{tr('ui.archivedAcrossAllPatientEncounters')}</span>
              </div>

              <table className="admin-table">
                <thead>
                  <tr>
                    <th>{tr('ui.dateTime')}</th>
                    <th>{tr('ui.patientName')}</th>
                    <th>{tr('ui.consultationMode')}</th>
                    <th>{tr('ui.outcome')}</th>
                    <th>{tr('ui.rxIssued')}</th>
                  </tr>
                </thead>
                <tbody>
                  {selectedDocObj.encounters.map((enc, idx) => (
                    <tr key={idx}>
                      <td>{enc.time}</td>
                      <td><b>{enc.ptName}</b></td>
                      <td><span className={`badge ${enc.badgeCls}`}>{enc.mode}</span></td>
                      <td>{enc.diagnosis}</td>
                      <td><span className="badge badge-blue">{enc.rx}</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>

            </div>

            <div className="admin-modal-foot" style={{ padding: '14px 22px', background: '#F8FAFC', borderTop: '1px solid #E2E8F0', display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <span style={{ fontSize: '11px', color: '#64748B' }}>{selectedDocObj.professionalVerificationStatus === 'VERIFIED' ? tr('ui.professionalRegistrationVerifiedCredenti') : ''}</span>
              <div style={{ display: 'flex', gap: '8px' }}>
                <button
                  className="admin-btn-sec"
                  disabled={dataRightsBusy === selectedDoctorKey}
                  onClick={() => selectedDoctorKey && handleExportDoctorData(selectedDoctorKey, selectedDocObj.name)}
                >
                  {dataRightsBusy === selectedDoctorKey ? tr('ui2.working') : tr('ui2.exportDataJson')}
                </button>
                <button
                  className="admin-btn-sec"
                  style={{ color: '#DC2626', borderColor: '#FCA5A5' }}
                  disabled={dataRightsBusy === selectedDoctorKey}
                  onClick={() => selectedDoctorKey && handleEraseDoctorData(selectedDoctorKey, selectedDocObj?.name || 'this doctor')}
                >
                  {tr('ui.eraseAnonymizeData')}
                </button>
                {(selectedDocObj.professionalVerificationStatus === 'VERIFIED' || selectedDocObj.professionalVerificationStatus === 'REVOKED') && (
                  <button
                    className="admin-btn-sec"
                    onClick={() => requestNavigation(() => { setVerificationFocus(selectedDoctorKey); setSelectedDoctorKey(null); setActiveAdminPage('verification'); })}
                  >
                    {tr(selectedDocObj.professionalVerificationStatus === 'VERIFIED' ? 'withdrawal.withdraw' : 'withdrawal.reinstate')}
                  </button>
                )}
                <button className="admin-btn-sec" onClick={() => setSelectedDoctorKey(null)}>{tr('ui.closeDossier')}</button>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* After the doctor's window, so that it opens on top of it. */}
      {exportRequest && <ExportPasswordDialog request={exportRequest} onClose={() => setExportRequest(null)} />}

      {/* ── MODAL 3: LOG DETAIL MODAL ── */}
      {selectedLogObj && (
        <div className="admin-modal-backdrop" id="adminLogDetailModal" style={{ display: 'flex' }} onClick={(e) => { if (e.target === e.currentTarget) setSelectedLogId(null); }}>
          <div className="admin-modal-card" style={{ maxWidth: '920px' }}>
            <div style={{ background: 'linear-gradient(90deg, var(--afya-sidebar-top), #0b6b55)', color: '#fff', padding: '18px 22px', display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: '12px' }}>
                <div style={{ width: '42px', height: '42px', flexShrink: 0, borderRadius: '12px', background: '#DC2626', color: '#fff', display: 'grid', placeItems: 'center', fontWeight: 800, fontSize: '18px' }}>
                  ⚠️
                </div>
                <div>
                  <div style={{ display: 'flex', alignItems: 'center', gap: '8px', flexWrap: 'wrap' }}>
                    <span style={{ fontSize: '16px', fontWeight: 800, letterSpacing: '0.5px', fontFamily: 'monospace' }}>{selectedLogObj.traceId}</span>
                    <span className="badge" style={{ background: '#FEE2E2', color: '#991B1B', fontWeight: 800 }}>{selectedLogObj.severity}</span>
                    <span className="badge" style={{ background: selectedLogObj.status === 'RESOLVED' ? '#DCFCE7' : '#FEF3C7', color: selectedLogObj.status === 'RESOLVED' ? '#166534' : '#D97706', fontWeight: 800 }}>
                      {selectedLogObj.status}
                    </span>
                  </div>
                  <div style={{ fontSize: '11.5px', color: '#94A3B8', marginTop: '3px' }}>{tr('extra.loggedAt', { time: selectedLogObj.timeFormatted, relative: selectedLogObj.relativeTime })}</div>
                </div>
              </div>
              <button aria-label={tr('common.close')} onClick={() => setSelectedLogId(null)} style={{ background: 'transparent', border: 'none', color: '#94A3B8', fontSize: '20px', cursor: 'pointer' }}>✕</button>
            </div>

            <div style={{ padding: '22px', overflowY: 'auto', flex: 1, display: 'flex', flexDirection: 'column', gap: '18px' }}>
              <div style={{ background: '#F8FAFC', border: '1px solid #E2E8F0', borderRadius: '14px', padding: '16px' }}>
                <div style={{ fontSize: '11px', fontWeight: 800, color: '#475569', textTransform: 'uppercase', letterSpacing: '0.5px', marginBottom: '12px', display: 'flex', justifyContent: 'space-between' }}>
                  <span>{tr('extra.impactedUser')}</span>
                  <span className="badge badge-green">{tr('extra.roleAccount', { role: selectedLogObj.user.role })}</span>
                </div>
                <div className="admin-modal-cols" style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '14px' }}>
                  <div style={{ display: 'flex', alignItems: 'center', gap: '12px' }}>
                    <div style={{ width: '42px', height: '42px', flexShrink: 0, borderRadius: '50%', background: selectedLogObj.user.avatarBg, color: '#fff', display: 'grid', placeItems: 'center', fontWeight: 800, fontSize: '14px' }}>
                      {selectedLogObj.user.avatar}
                    </div>
                    <div>
                      <div style={{ fontSize: '14px', fontWeight: 800, color: '#0F172A' }}>{selectedLogObj.user.name} ({selectedLogObj.user.ageGender})</div>
                      <div style={{ fontSize: '11px', color: '#64748B' }}>{tr('extra.idLabel')}: {selectedLogObj.user.id} • {selectedLogObj.user.phone}</div>
                    </div>
                  </div>
                  <div style={{ display: 'flex', flexDirection: 'column', gap: '3px', fontSize: '11.5px' }}>
                    <div><b style={{ color: '#475569' }}>{tr('extra.deviceLabel')}</b> <span style={{ color: '#0F172A' }}>{selectedLogObj.user.device}</span></div>
                    <div><b style={{ color: '#475569' }}>{tr('extra.appBuildLabel')}</b> <span style={{ color: '#0F172A' }}>{selectedLogObj.user.appVersion}</span></div>
                    <div><b style={{ color: '#475569' }}>{tr('extra.networkLabel')}</b> <span style={{ color: '#0F172A' }}>{selectedLogObj.user.network}</span></div>
                  </div>
                </div>
              </div>

              <div style={{ background: '#FFF1F2', border: '1px solid #FECDD3', borderRadius: '14px', padding: '16px' }}>
                <div style={{ fontSize: '11px', fontWeight: 800, color: '#9F1239', textTransform: 'uppercase', letterSpacing: '0.5px', marginBottom: '10px' }}>
                  {tr('extra.rootCause')}
                </div>
                <div className="admin-modal-cols" style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '12px', marginBottom: '12px' }}>
                  <div>
                    <div style={{ fontSize: '10.5px', color: '#881337', fontWeight: 700 }}>{tr('extra.subsystemCodename')}</div>
                    <div style={{ fontSize: '13px', fontWeight: 800, color: '#9F1239', marginTop: '2px', fontFamily: 'monospace' }}>{selectedLogObj.subsystem}</div>
                  </div>
                  <div>
                    <div style={{ fontSize: '10.5px', color: '#881337', fontWeight: 700 }}>{tr('extra.componentCodename')}</div>
                    <div style={{ fontSize: '12px', fontFamily: 'monospace', fontWeight: 700, color: '#9F1239', marginTop: '2px' }}>{selectedLogObj.component}</div>
                  </div>
                  <div>
                    <div style={{ fontSize: '10.5px', color: '#881337', fontWeight: 700 }}>{tr('extra.errorCodeHttp')}</div>
                    <div style={{ fontSize: '12px', fontFamily: 'monospace', fontWeight: 700, color: '#9F1239', marginTop: '2px' }}>{selectedLogObj.errorCode}{selectedLogObj.httpStatus ? ` (HTTP ${selectedLogObj.httpStatus})` : ''}</div>
                  </div>
                  <div>
                    <div style={{ fontSize: '10.5px', color: '#881337', fontWeight: 700 }}>{tr('extra.endpointOccurrences')}</div>
                    <div style={{ fontSize: '12px', fontFamily: 'monospace', fontWeight: 700, color: '#9F1239', marginTop: '2px', wordBreak: 'break-all' }}>{selectedLogObj.endpoint || '—'} • {tr('extra.seenTimes', { count: selectedLogObj.occurrenceCount })}</div>
                  </div>
                  <div>
                    <div style={{ fontSize: '10.5px', color: '#881337', fontWeight: 700 }}>{tr('extra.screenOperation')}</div>
                    <div style={{ fontSize: '12px', fontFamily: 'monospace', fontWeight: 700, color: '#9F1239', marginTop: '2px' }}>{selectedLogObj.failedPart}</div>
                  </div>
                </div>
                <div style={{ background: '#fff', border: '1px solid #FDA4AF', borderRadius: '10px', padding: '12px' }}>
                  <div style={{ fontSize: '10.5px', color: '#64748B', fontWeight: 700 }}>{tr('extra.errorSummary')}</div>
                  <div style={{ fontSize: '12px', color: '#9F1239', marginTop: '2px', lineHeight: 1.45 }}>{selectedLogObj.errorMessage}</div>
                </div>
              </div>

              <div style={{ background: '#0F172A', borderRadius: '14px', padding: '16px', color: '#E2E8F0' }}>
                <div style={{ fontSize: '11px', fontWeight: 800, color: '#94A3B8', textTransform: 'uppercase', letterSpacing: '0.5px', marginBottom: '8px' }}>
                  {tr('extra.stackTrace')}
                </div>
                <pre style={{ margin: 0, fontFamily: 'monospace', fontSize: '11px', lineHeight: 1.55, color: '#38BDF8', whiteSpace: 'pre-wrap', wordBreak: 'break-all', maxHeight: '180px', overflowY: 'auto' }}>
                  {selectedLogObj.stackTrace}
                </pre>
              </div>
            </div>

            <div className="admin-modal-foot" style={{ padding: '14px 22px', background: '#F8FAFC', borderTop: '1px solid #E2E8F0', display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <button className="admin-btn-sec" onClick={() => setSelectedLogId(null)}>{tr('ui.closeDossier')}</button>
              <div style={{ display: 'flex', gap: '8px' }}>
                {selectedLogObj.status === 'UNRESOLVED' && (
                  <button disabled={logActionBusy === selectedLogObj.id} className="slot-subtle-btn" style={{ background: '#EFF6FF', color: '#1D4ED8', border: '1px solid #BFDBFE', padding: '8px 14px', borderRadius: '8px', fontSize: '11.5px', fontWeight: 750, cursor: 'pointer' }} onClick={() => handleAcknowledgeLog(selectedLogObj.id)}>
                    {tr('extra.acknowledgeBtn')}
                  </button>
                )}
                {selectedLogObj.status !== 'RESOLVED' ? (
                  <button disabled={logActionBusy === selectedLogObj.id} className="admin-btn-pri" onClick={() => handleResolveLog(selectedLogObj.id)} style={{ padding: '8px 16px', fontSize: '11.5px' }}>
                    {tr('extra.markResolvedBtn')}
                  </button>
                ) : (
                  <span className="badge badge-green" style={{ padding: '8px 16px', fontSize: '11.5px' }}>✓ {tr('ui.resolved')}{selectedLogObj.resolutionNote ? `: ${selectedLogObj.resolutionNote}` : ''}</span>
                )}
              </div>
            </div>
          </div>
        </div>
      )}

      {/* ── MODAL 5: GRIEVANCE DETAIL MODAL ── */}
      {selectedGrvObj && (
        <div className="admin-modal-backdrop" id="adminGrievanceDetailModal" style={{ display: 'flex' }} onClick={(e) => { if (e.target === e.currentTarget) setSelectedGrievanceId(null); }}>
          <div className="admin-modal-card" style={{ maxWidth: '840px', width: '95%' }}>
            <div style={{ padding: '16px 20px', borderBottom: '1px solid #E2E8F0', display: 'flex', justifyContent: 'space-between', alignItems: 'center', background: '#FAFAFA' }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
                <div style={{ width: '36px', height: '36px', flexShrink: 0, borderRadius: '10px', background: '#FEE2E2', color: '#DC2626', display: 'grid', placeItems: 'center', fontSize: '18px' }}>⚖️</div>
                <div>
                  <div style={{ display: 'flex', alignItems: 'center', gap: '8px', flexWrap: 'wrap' }}>
                    <span style={{ fontSize: '16px', fontWeight: 800, color: '#0F172A' }}>{selectedGrvObj.id}</span>
                    <span className={`badge ${selectedGrvObj.target === 'DOCTOR' ? 'badge-rose' : 'badge-blue'}`}>{selectedGrvObj.target === 'DOCTOR' ? tr('ui2.againstDoctor') : tr('ui2.againstSystem')}</span>
                    <span className="badge badge-amber">{selectedGrvObj.status.replace(/_/g, ' ')}</span>
                  </div>
                  <div style={{ fontSize: '11px', color: '#64748B', marginTop: '2px' }}>{tr('mix.filedRef', { time: selectedGrvObj.timeFormatted, ref: selectedGrvObj.consultationId })}</div>
                </div>
              </div>
              <button aria-label={tr('common.close')} onClick={() => setSelectedGrievanceId(null)} style={{ background: 'transparent', border: 'none', color: '#94A3B8', fontSize: '20px', cursor: 'pointer' }}>✕</button>
            </div>

            <div style={{ padding: '20px', maxHeight: 'calc(85vh - 130px)', overflowY: 'auto', display: 'flex', flexDirection: 'column', gap: '16px' }}>
              <div className="admin-modal-cols" style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '14px' }}>
                <div style={{ border: '1px solid #E2E8F0', borderRadius: '10px', padding: '12px 14px', background: '#F8FAFC' }}>
                  <div style={{ fontSize: '10.5px', fontWeight: 750, color: '#475569', textTransform: 'uppercase', marginBottom: '6px' }}>{tr('ui.complainantPatient')}</div>
                  <div style={{ fontSize: '14px', fontWeight: 800, color: '#0F172A' }}>{selectedGrvObj.patient.name} ({selectedGrvObj.patient.ageGender})</div>
                  <div style={{ fontSize: '11.5px', color: '#64748B', marginTop: '2px' }}>{tr('mix.phonePrefix')}{selectedGrvObj.patient.phone}</div>
                </div>

                <div style={{ border: '1px solid #E2E8F0', borderRadius: '10px', padding: '12px 14px', background: '#F8FAFC' }}>
                  <div style={{ fontSize: '10.5px', fontWeight: 750, color: '#475569', textTransform: 'uppercase', marginBottom: '6px' }}>{tr('ui.treatingDoctor')}</div>
                  <div style={{ fontSize: '14px', fontWeight: 800, color: '#0F172A' }}>{selectedGrvObj.doctor.name}</div>
                  <div style={{ fontSize: '11.5px', color: '#64748B', marginTop: '2px' }}>{selectedGrvObj.doctor.registrationNumber}</div>
                </div>
              </div>

              <div style={{ border: '1.5px solid #FCA5A5', borderRadius: '12px', background: '#FFF5F5', padding: '14px 16px' }}>
                <div style={{ fontSize: '12.5px', fontWeight: 800, color: '#991B1B' }}>{selectedGrvObj.category}</div>
                <div style={{ fontSize: '12px', lineHeight: 1.5, color: '#450A0A', background: '#FFFFFF', border: '1px solid #FECACA', borderRadius: '8px', padding: '10px 12px', fontStyle: 'italic', marginTop: '6px' }}>
                  &quot;{selectedGrvObj.patientStatement}&quot;
                </div>
              </div>

              <div style={{ border: '1px solid #CBD5E1', borderRadius: '10px', padding: '14px 16px', background: '#F8FAFC' }}>
                <div style={{ fontSize: '11px', fontWeight: 800, color: '#1E293B', textTransform: 'uppercase', marginBottom: '10px' }}>{tr('ui.forensicTelemetrySystemAudit')}</div>
                <div className="admin-modal-cols" style={{ display: 'grid', gridTemplateColumns: 'repeat(3, 1fr)', gap: '8px', marginBottom: '12px' }}>
                  <div style={{ background: '#fff', border: '1px solid #E2E8F0', padding: '8px 10px', borderRadius: '8px', textAlign: 'center' }}>
                    <div style={{ fontSize: '10px', color: '#64748B' }}>{tr('ui.callDuration')}</div>
                    <div style={{ fontSize: '12px', fontWeight: 800, color: '#DC2626' }}>{selectedGrvObj.telemetryEvidence.callDuration}</div>
                  </div>
                  <div style={{ background: '#fff', border: '1px solid #E2E8F0', padding: '8px 10px', borderRadius: '8px', textAlign: 'center' }}>
                    <div style={{ fontSize: '10px', color: '#64748B' }}>{tr('ui.webrtcAudioVideo')}</div>
                    <div style={{ fontSize: '12px', fontWeight: 800, color: '#059669' }}>{selectedGrvObj.telemetryEvidence.connectionStatus}</div>
                  </div>
                  <div style={{ background: '#fff', border: '1px solid #E2E8F0', padding: '8px 10px', borderRadius: '8px', textAlign: 'center' }}>
                    <div style={{ fontSize: '10px', color: '#64748B' }}>{tr('ui.ePrescription')}</div>
                    <div style={{ fontSize: '12px', fontWeight: 800, color: '#DC2626' }}>{selectedGrvObj.telemetryEvidence.rxIssued}</div>
                  </div>
                </div>
              </div>

              {selectedGrvObj.backendId && <GrievanceInvestigation key={selectedGrvObj.backendId} grievanceId={selectedGrvObj.backendId} />}

              <label>Investigation decision notes
                <textarea className="auth-input" aria-label={tr('ui.investigationDecisionNotes')} minLength={8} maxLength={1000} value={adjudicationNotes} onChange={e => setAdjudicationNotes(e.target.value)} placeholder={tr('ui.recordTheEvidenceAndReasonFor')} />
              </label>

              {selectedGrvObj.adjudication && (
                <div style={{ border: '1px solid #86EFAC', borderRadius: '10px', padding: '12px 14px', background: '#F0FDF4' }}>
                  <div style={{ fontSize: '11px', fontWeight: 750, color: '#166534', textTransform: 'uppercase', marginBottom: '4px' }}>{tr('ui.adjudicationDecisionRecorded')}</div>
                  <div style={{ fontSize: '12px', color: '#14532D' }}>{selectedGrvObj.adjudication.notes}</div>
                </div>
              )}
            </div>

            <div className="admin-modal-foot" style={{ padding: '14px 20px', background: '#F8FAFC', borderTop: '1px solid #E2E8F0', display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <button className="admin-btn-sec" onClick={() => setSelectedGrievanceId(null)}>{tr('ui.close')}</button>
              <div style={{ display: 'flex', gap: '8px' }}>
                <button disabled={adjudicationBusy || !selectedGrvObj.backendId || adjudicationNotes.trim().length < 8} className="admin-btn-pri" onClick={() => handleAdjudicateGrievance(selectedGrvObj.backendId!, 'WARN')} style={{ background: '#DC2626', borderColor: '#DC2626' }}>
                  <span>{tr('ui.recordDoctorWarning')}</span>
                </button>
                <button disabled={adjudicationBusy || !selectedGrvObj.backendId || adjudicationNotes.trim().length < 8} className="admin-btn-sec" onClick={() => handleAdjudicateGrievance(selectedGrvObj.backendId!, 'RESOLVE')}>
                  <span>{tr('ui.dismissGrievance')}</span>
                </button>
              </div>
            </div>
          </div>
        </div>
      )}


    </div>
  );
}
