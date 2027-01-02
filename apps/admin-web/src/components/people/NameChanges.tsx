// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect,useState} from 'react';
import {CheckCircle2,XCircle} from 'lucide-react';
import {tr} from '@/lib/i18n';
import {apiErrorMessage} from '@/lib/i18n/apiErrors';
import {decideNameChange,listNameChanges,type WaitingName} from '@/lib/peopleApi';
import {Card,LoadFailed,eatDate} from '../ui/afya';
import {ReasonDialog,type ReasonRequest} from '../ui/ReasonDialog';
import {initialsOf} from './PatientsDirectory';

/**
 * New names of people who were already checked (product owner, 2026-12-28).
 * Patients see the old name until an Admin accepts the new one. Nothing shows
 * while no name waits. `registration` finds a doctor's KMPDC number.
 */
export function NameChanges({role,registration,onDecided}:{role:WaitingName['role'];registration?:(profileId:string)=>string|undefined;onDecided:()=>void}){
  const [names,setNames]=useState<WaitingName[]>([]);const [failed,setFailed]=useState(false);const [revision,setRevision]=useState(0);
  const [busyId,setBusyId]=useState<string|null>(null);const [error,setError]=useState('');const [asking,setAsking]=useState<ReasonRequest|null>(null);
  useEffect(()=>{let active=true;listNameChanges().then(all=>{if(active){setNames(all.filter(n=>n.role===role));setFailed(false);}}).catch(()=>{if(active)setFailed(true);});return()=>{active=false;};},[role,revision]);
  const doctor=role==='DOCTOR';

  // Another Admin may have decided it first, so the list is read again either way.
  async function decide(name:WaitingName,accept:boolean,reason?:string){
    try{await decideNameChange(name.id,accept,reason);setNames(list=>list.filter(n=>n.id!==name.id));onDecided();}
    finally{setRevision(v=>v+1);}
  }
  async function accept(name:WaitingName){
    if(busyId)return;
    setBusyId(name.id);setError('');
    try{await decide(name,true);}catch(e){setError(apiErrorMessage(e,tr('names.failed')));}finally{setBusyId(null);}
  }
  const keep=(name:WaitingName)=>{setError('');setAsking({
    title:tr('names.keepTitle'),what:`${name.old_name} → ${name.new_name}`,action:tr('names.keep'),failed:tr('names.failed'),
    effects:[tr('names.oldStays'),tr(doctor?'names.doctorTold':'names.peerTold'),tr('names.askAgain')],
    label:tr(doctor?'names.doctorReason':'names.peerReason'),run:reason=>decide(name,false,reason)});};

  if(failed)return <LoadFailed onRetry={()=>setRevision(v=>v+1)}>{tr('names.loadFailed')}</LoadFailed>;
  if(!names.length&&!error&&!asking)return null;
  return <>
    <Card title={tr('names.title',{count:names.length})} subtitle={tr(doctor?'names.doctorHint':'names.peerHint')}>
      {error&&<div className="afya-login-error" role="alert" style={{marginBottom:12}}>{error}</div>}
      {names.length>0&&<div className="afya-table-wrap"><table className="admin-table">
        <thead><tr><th>{tr('names.now')}</th><th>{tr('names.next')}</th>{doctor&&<th>{tr('ui.kmpdcReg')}</th>}<th>{tr('names.asked')}</th><th style={{textAlign:'right'}}>{tr('ui.actions')}</th></tr></thead>
        <tbody>{names.map(n=><tr key={n.id}>
          <td><div style={{display:'flex',alignItems:'center',gap:10}}><span className="afya-avatar" aria-hidden>{initialsOf(n.old_name.replace(/^Dr\.?\s*/i,''))}</span><span style={{fontWeight:700}}>{n.old_name}</span></div></td>
          <td style={{fontWeight:700,color:'var(--afya-green-ink)'}}>{n.new_name}</td>
          {doctor&&<td>{(n.profile_id&&registration?.(n.profile_id))||'—'}</td>}
          <td style={{whiteSpace:'nowrap'}}>{eatDate(n.created_at)}</td>
          <td><div style={{display:'flex',justifyContent:'flex-end',gap:8,flexWrap:'wrap'}}>
            <button type="button" className="afya-btn-danger" aria-label={`${tr('names.keep')}: ${n.old_name}`} disabled={!!busyId} onClick={()=>keep(n)}><XCircle size={15} aria-hidden/>{tr('names.keep')}</button>
            <button type="button" className="afya-btn-primary" aria-label={`${tr('names.accept')}: ${n.new_name}`} disabled={!!busyId} onClick={()=>void accept(n)}><CheckCircle2 size={15} aria-hidden/>{busyId===n.id?tr('ui2.working'):tr('names.accept')}</button>
          </div></td>
        </tr>)}</tbody>
      </table></div>}
    </Card>
    {asking&&<ReasonDialog request={asking} onClose={()=>setAsking(null)}/>}
  </>;
}
