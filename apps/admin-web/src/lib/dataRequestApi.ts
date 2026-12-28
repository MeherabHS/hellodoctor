// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {request} from './api';

/** What a patient asked about their account or data, from the Patient app ("Legal & your data"). */
export type DataRequestType = 'ACCESS' | 'CORRECTION' | 'DELETION' | 'WITHDRAWAL' | 'RESTRICTION' | 'PORTABILITY' | 'COMPLAINT';
export type DataRequestStatus = 'SUBMITTED' | 'IN_REVIEW' | 'COMPLETED' | 'DECLINED';
/** What an Admin can answer with. */
export type DataRequestAnswer = Exclude<DataRequestStatus, 'SUBMITTED'>;
export interface DataRequest {
  id: string;
  request_type: DataRequestType;
  /** The patient's own words. */
  details: string;
  status: DataRequestStatus;
  response: string | null;
  created_at: string;
  updated_at: string;
  /** Null when the patient's profile has been deleted. */
  patient_id: string | null;
  patient_name: string | null;
}
export const listDataRequests = (closed: boolean) => request<DataRequest[]>(`/admin/patient-data-requests${closed ? '?closed=true' : ''}`);
/** Needs the Admin's own password every time (product owner, 2026-12-28). */
export const answerDataRequest = (id: string, status: DataRequestAnswer, response: string, password: string) =>
  request<DataRequest>(`/admin/patient-data-requests/${encodeURIComponent(id)}`, {method: 'PATCH', body: JSON.stringify({status, response, current_password: password})});
