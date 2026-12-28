// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {tr,type MessageKey} from '@/lib/i18n';
import {useState} from 'react';
import {Ban,RotateCcw,XCircle} from 'lucide-react';
import {changeDoctorStanding,type AdminDoctor,type OpenBooking} from '../../lib/api';
import {blogErrorMessage} from '../../lib/blogErrors';
import {Card,Chip} from '../ui/afya';
import {cancelBooking} from '../../lib/peopleApi';
import {ReasonDialog} from '../ui/ReasonDialog';
import {eatDateTime} from './PeerDirectory';

export type Standing='VERIFIED'|'REVOKED';
const REASON_MAX=1000;
const HOW:Record<string,MessageKey>={VIDEO:'withdrawal.video',CALL:'ui.call'};

/**
 * Withdraws a verified doctor or puts a withdrawn one back (product owner,
 * 2026-12-27). Booked consultations stay and nobody tells the patients, so the
 * Admin sees who they are before deciding. `bookings` is undefined while they
 * load and null when they could not be loaded.
 */
export function StandingForm({doctor,status,bookings,onOpenPatient,onCancel,onChanged}:{doctor:{id:string;name:string};status:Standing;bookings:OpenBooking[]|null|undefined;onOpenPatient?:(id:string)=>void;onCancel:()=>void;onChanged:(status:AdminDoctor['professional_verification_status'])=>void}){
  const [reason,setReason]=useState('');const [busy,setBusy]=useState(false);const [error,setError]=useState<string|null>(null);
  const withdrawing=status==='VERIFIED';
  async function confirm(){
    if(!reason.trim()){setError(tr('withdrawal.reasonNeeded'));return;}
    setBusy(true);setError(null);
    try{onChanged((await changeDoctorStanding(doctor.id,withdrawing?'revoke':'reinstate',reason.trim())).professional_verification_status);}
    catch(e){setError(blogErrorMessage(e));setBusy(false);}
  }
  return <Card title={tr(withdrawing?'withdrawal.withdrawTitle':'withdrawal.reinstateTitle',{name:doctor.name})} subtitle={tr(withdrawing?'withdrawal.withdrawEffects':'withdrawal.reinstateEffects')}>
    {withdrawing&&<BookedPatients bookings={bookings} onOpenPatient={onOpenPatient}/>}
    <div className="afya-form">
      <label htmlFor="standing-reason">{tr('withdrawal.reason')}</label>
      <textarea id="standing-reason" rows={3} maxLength={REASON_MAX} value={reason} disabled={busy} aria-describedby="standing-hint" onChange={e=>setReason(e.target.value)}/>
      <span id="standing-hint" className="afya-stat-note">{tr(withdrawing?'withdrawal.withdrawHint':'withdrawal.reinstateHint')}</span>
    </div>
    {error&&<div className="afya-login-error" role="alert" style={{marginTop:10}}>{error}</div>}
    <div style={{display:'flex',justifyContent:'flex-end',gap:10,flexWrap:'wrap',marginTop:14}}>
      <button type="button" className="afya-btn-secondary" disabled={busy} onClick={onCancel}>{tr('common.cancel')}</button>
      <button type="button" className={withdrawing?'afya-btn-danger':'afya-btn-primary'} disabled={busy} onClick={()=>void confirm()}>{withdrawing?<Ban size={16} aria-hidden/>:<RotateCcw size={16} aria-hidden/>}{busy?tr('ui2.working'):tr(withdrawing?'withdrawal.withdraw':'withdrawal.reinstate')}</button>
    </div>
  </Card>;
}

/** The patients still waiting for this doctor, soonest first. `onCancel` is for a doctor who can no longer see them. */
export function BookedPatients({bookings,onOpenPatient,onCancel}:{bookings:OpenBooking[]|null|undefined;onOpenPatient?:(id:string)=>void;onCancel?:(booking:OpenBooking)=>void}){
  if(bookings===undefined)return <p className="afya-stat-note">{tr('ui.loading')}</p>;
  if(bookings===null)return <div className="afya-login-error" role="alert">{tr('withdrawal.bookingsUnknown')}</div>;
  if(!bookings.length)return <p className="afya-stat-note" style={{margin:0}}>{tr('withdrawal.bookingsNone')}</p>;
  return <>
    <p style={{margin:'0 0 10px',fontSize:13.5}}><strong>{bookings.length===1?tr('withdrawal.bookingsOne'):tr('withdrawal.bookingsMany',{count:bookings.length})}</strong> {tr(onCancel?'withdrawal.bookingsCancel':'withdrawal.bookingsStay')}</p>
    <BookingRows bookings={bookings} who={b=>b.patient_name} onOpen={onOpenPatient&&(b=>onOpenPatient(b.patient_id))} onCancel={onCancel}/>
  </>;
}

/** One line per booking: when, with whom, how, and the button that cancels it. */
export function BookingRows({bookings,who,onOpen,onCancel}:{bookings:OpenBooking[];who:(booking:OpenBooking)=>string;onOpen?:(booking:OpenBooking)=>void;onCancel?:(booking:OpenBooking)=>void}){
  return <ul className="afya-timeline-list">{bookings.map(b=><li key={b.appointment_id}>
    <span className="afya-timeline-time">{eatDateTime(b.start_time)}</span>
    <span>{onOpen?<button type="button" className="afya-link-btn" onClick={()=>onOpen(b)}>{who(b)}</button>:who(b)}<span className="afya-stat-note" style={{display:'block'}}>{b.appointment_number}</span></span>
    <span style={{display:'flex',alignItems:'center',justifyContent:'flex-end',gap:12,flexWrap:'wrap'}}>
      <Chip tone="neutral">{tr(HOW[b.modality]??'withdrawal.chat')}</Chip>
      {onCancel&&<button type="button" className="afya-btn-danger" style={{whiteSpace:'nowrap'}} aria-label={`${tr('withdrawal.cancel')}: ${who(b)}, ${b.appointment_number}`} onClick={()=>onCancel(b)}><XCircle size={15} aria-hidden/>{tr('withdrawal.cancel')}</button>}
    </span>
  </li>)}</ul>;
}

/** Cancels one booking that cannot take place. `who` is as in the list, `told` says who hears about it. */
export function CancelBooking({booking,who,told,cancel=cancelBooking,onClose,onCancelled}:{booking:OpenBooking;who:string;told:string;cancel?:(id:string,reason:string)=>Promise<unknown>;onClose:()=>void;onCancelled:(id:string)=>void}){
  return <ReasonDialog onClose={onClose} request={{
    title:tr('withdrawal.cancelTitle'),what:`${who} · ${eatDateTime(booking.start_time)} · ${booking.appointment_number}`,
    effects:[told,tr('withdrawal.cancelReason')],label:tr('access.reason'),action:tr('withdrawal.cancel'),back:tr('withdrawal.goBack'),min:8,failed:tr('withdrawal.cancelFailed'),
    run:async reason=>{await cancel(booking.appointment_id,reason);onCancelled(booking.appointment_id);}}}/>;
}
