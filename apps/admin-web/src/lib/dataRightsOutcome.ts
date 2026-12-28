// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { tr, type MessageKey } from './i18n/core.ts';

type ErasureResult = {
  outcome: 'HARD_DELETED' | 'ANONYMIZED' | 'PENDING';
  job_id?: string;
};

type Subject = 'Patient' | 'Doctor' | 'Peer';
const TEXT: Record<Subject, {erased: MessageKey; anonymized: MessageKey; retained: MessageKey}> = {
  Patient: {erased: 'lib.patientDataErased', anonymized: 'lib.patientDataAnonymized', retained: 'lib.retainedClinicalHistory'},
  Doctor: {erased: 'lib.doctorDataErased', anonymized: 'lib.doctorDataAnonymized', retained: 'lib.retainedConsultationHistory'},
  Peer: {erased: 'lib.peerDataErased', anonymized: 'lib.peerDataAnonymized', retained: 'lib.retainedSupportHistory'},
};

export function dataRightsNotice(result: ErasureResult, subject: Subject, refreshed = true) {
  let title: string;
  let message: string;
  let level: 'success' | 'warning' = 'success';
  let icon = '🗑️';
  switch (result.outcome) {
    case 'PENDING':
      title = tr('lib.erasurePending');
      message = tr('lib.erasurePendingMessage', { reference: result.job_id || tr('lib.savedRequest') });
      level = 'warning';
      icon = '⏳';
      break;
    case 'HARD_DELETED':
      title = tr(TEXT[subject].erased);
      message = tr('lib.noRetainedHistory');
      break;
    case 'ANONYMIZED':
      title = tr(TEXT[subject].anonymized);
      message = tr(TEXT[subject].retained);
      break;
    default:
      throw new Error(tr('lib.unrecognizedErasureOutcome'));
  }
  if (!refreshed) {
    message += tr('lib.dashboardRefreshFailed');
    level = 'warning';
  }
  return { title, message, level, icon };
}
