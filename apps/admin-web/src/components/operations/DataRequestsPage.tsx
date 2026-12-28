// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useCallback, useEffect, useRef, useState} from 'react';
import {MessageSquareReply, UserRound, X} from 'lucide-react';
import {tr, type MessageKey} from '@/lib/i18n';
import {parseApiError} from '@/lib/i18n/apiErrors';
import {answerDataRequest, listDataRequests, type DataRequest, type DataRequestAnswer, type DataRequestStatus} from '../../lib/dataRequestApi';
import {Card, Chip, EmptyState, LoadFailed, PageHead, Tabs, eatDate, type ChipTone} from '../ui/afya';

/**
 * Operations & Safety → Account & Data Requests (product owner, 2026-12-28):
 * what patients ask for in "Legal & your data", such as deleting their
 * account. Requests were saved before, but no Admin was told or could see
 * them. Deleting itself stays on the patient's record, with its own checks.
 */
type TabId = 'open' | 'closed';
const TONE: Record<DataRequestStatus, ChipTone> = {SUBMITTED: 'warn', IN_REVIEW: 'purple', COMPLETED: 'success', DECLINED: 'neutral'};
const ANSWERS: DataRequestAnswer[] = ['IN_REVIEW', 'COMPLETED', 'DECLINED'];
const text = (group: 'type' | 'status' | 'answer', code: string) => tr(`dataRequests.${group}_${code}` as MessageKey);
const daysSince = (iso: string) => Math.max(0, Math.floor((Date.now() - new Date(iso).getTime()) / 86_400_000));

export function DataRequestsPage({onOpenPatient, onOpenCount}: {onOpenPatient: (patientId: string) => void; onOpenCount?: (open: number) => void}) {
  const [tab, setTab] = useState<TabId>('open');
  const [rows, setRows] = useState<DataRequest[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [revision, setRevision] = useState(0);
  const [answering, setAnswering] = useState<DataRequest | null>(null);
  const report = useRef(onOpenCount);
  useEffect(() => { report.current = onOpenCount; });

  useEffect(() => {
    let active = true;
    listDataRequests(tab === 'closed').then(list => {
      if (!active) return;
      setRows(list); setFailed(false);
      if (tab === 'open') report.current?.(list.length);
    }).catch(() => { if (active) setFailed(true); });
    return () => { active = false; };
  }, [tab, revision]);
  const reload = useCallback(() => setRevision(n => n + 1), []);
  function show(next: TabId) { if (next !== tab) { setRows(null); setFailed(false); setTab(next); } }

  return <div className="afya-stack">
    <PageHead title={tr('dataRequests.title')} subtitle={tr('dataRequests.subtitle')} />
    <Card>
      <Tabs label={tr('dataRequests.title')} value={tab} onChange={show} items={[
        {id: 'open', label: tr('dataRequests.open'), count: tab === 'open' ? rows?.length : undefined},
        {id: 'closed', label: tr('dataRequests.closed')},
      ]} />
      {failed && <LoadFailed onRetry={reload}>{tr('dataRequests.notLoaded')}</LoadFailed>}
      <div className="admin-table-wrap">
        <table className="admin-table">
          <thead><tr>
            <th>{tr('dataRequests.request')}</th><th>{tr('ui.patient')}</th><th>{tr('dataRequests.words')}</th>
            <th>{tr('ui.status')}</th><th style={{textAlign: 'right'}}>{tr('ui.actions')}</th>
          </tr></thead>
          <tbody>{(rows ?? []).map(r => {
            const days = daysSince(r.created_at);
            return <tr key={r.id}>
              <td>
                <Chip tone={r.request_type === 'DELETION' ? 'danger' : 'info'}>{text('type', r.request_type)}</Chip>
                <div className="afya-stat-note" style={{marginTop: 4}}>{eatDate(r.created_at)}{tab === 'open' && days > 0 && ` · ${tr(days === 1 ? 'dataRequests.waitingOne' : 'dataRequests.waitingMany', {count: days})}`}</div>
              </td>
              <td style={{fontWeight: 650}}>{r.patient_name ?? tr('dataRequests.noProfile')}</td>
              <td style={{maxWidth: 380, whiteSpace: 'pre-wrap', overflowWrap: 'anywhere'}}>
                {r.details}
                {r.response && <div className="afya-stat-note" style={{marginTop: 6}}><strong>{tr('dataRequests.ourAnswer')}</strong> {r.response}</div>}
              </td>
              <td><Chip tone={TONE[r.status]}>{text('status', r.status)}</Chip></td>
              <td style={{textAlign: 'right', whiteSpace: 'nowrap'}}>
                {r.patient_id && <button type="button" className="afya-btn-secondary" onClick={() => onOpenPatient(r.patient_id!)}><UserRound size={15} aria-hidden />{tr('dataRequests.openRecord')}</button>}
                {tab === 'open' && <button type="button" className="afya-btn-primary" style={{marginLeft: 8}} onClick={() => setAnswering(r)}><MessageSquareReply size={15} aria-hidden />{tr('dataRequests.answer')}</button>}
              </td>
            </tr>;
          })}</tbody>
        </table>
        {!failed && rows === null && <EmptyState title={tr('common.loading')} />}
        {!failed && rows?.length === 0 && <EmptyState title={tr(tab === 'open' ? 'dataRequests.noneOpen' : 'dataRequests.noneClosed')} />}
      </div>
    </Card>
    {answering && <AnswerDialog request={answering} onClose={() => setAnswering(null)} onAnswered={() => { setAnswering(null); reload(); }} />}
  </div>;
}

function AnswerDialog({request, onClose, onAnswered}: {request: DataRequest; onClose: () => void; onAnswered: () => void}) {
  const [status, setStatus] = useState<DataRequestAnswer>(request.status === 'IN_REVIEW' ? 'COMPLETED' : 'IN_REVIEW');
  const [reply, setReply] = useState('');
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  async function send() {
    const words = reply.trim();
    if (!words) { setError(tr('dataRequests.writeAnswer')); return; }
    if (!password) { setError(tr('dataRequests.writePassword')); return; }
    setBusy(true); setError('');
    try {
      await answerDataRequest(request.id, status, words, password);
      onAnswered();
    } catch (e) {
      const {status: code} = parseApiError(e);
      setError(tr(code === 403 ? 'stepUp.wrong' : code === 429 ? 'stepUp.locked' : code === 409 ? 'ui2.thisChangedInTheMeantimeClose' : 'ui2.thisCouldNotBeSavedTry'));
      setPassword(''); setBusy(false);
    }
  }
  const title = text('type', request.request_type);
  return <div className="admin-modal-backdrop" role="dialog" aria-modal="true" aria-label={title} onClick={e => { if (e.target === e.currentTarget && !busy) onClose(); }}>
    <div className="admin-modal-card" style={{maxWidth: 560}}>
      <div className="afya-modal-head">
        <div><div className="afya-modal-title">{title}</div><div className="afya-modal-sub">{request.patient_name ?? tr('dataRequests.noProfile')}</div></div>
        <button type="button" className="afya-icon-btn" aria-label={tr('ui.close')} disabled={busy} onClick={onClose}><X size={18} /></button>
      </div>
      <div className="afya-form" style={{padding: '16px 22px'}}>
        <label htmlFor="data-request-status">{tr('dataRequests.decision')}</label>
        <select id="data-request-status" value={status} onChange={e => setStatus(e.target.value as DataRequestAnswer)}>
          {ANSWERS.map(code => <option key={code} value={code}>{text('answer', code)}</option>)}
        </select>
        {request.request_type === 'DELETION' && status === 'COMPLETED' && <span className="afya-stat-note" role="note">{tr('dataRequests.deleteFirst')}</span>}
        <label htmlFor="data-request-reply">{tr('dataRequests.reply')} *</label>
        <textarea id="data-request-reply" rows={4} maxLength={4000} value={reply} onChange={e => setReply(e.target.value)} />
        <span className="afya-stat-note">{tr('dataRequests.replyNote')}</span>
        <label htmlFor="data-request-password">{tr('stepUp.password')} *</label>
        <input id="data-request-password" type="password" autoComplete="current-password" maxLength={128} value={password} onChange={e => { setPassword(e.target.value); setError(''); }} />
        <span className="afya-stat-note">{tr('dataRequests.passwordNote')}</span>
        {error && <div className="afya-login-error" role="alert">{error}</div>}
      </div>
      <div className="afya-modal-foot">
        <button type="button" className="afya-btn-secondary" disabled={busy} onClick={onClose}>{tr('ui.cancel')}</button>
        <button type="button" className="afya-btn-primary" disabled={busy} onClick={() => void send()}>{busy ? tr('ui2.saving') : tr('dataRequests.sendAnswer')}</button>
      </div>
    </div>
  </div>;
}
