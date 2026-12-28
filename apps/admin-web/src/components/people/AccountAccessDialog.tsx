// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect,useRef,useState,type FormEvent} from 'react';
import {KeyRound,Power} from 'lucide-react';
import {tr} from '@/lib/i18n';
import {apiErrorMessage,parseApiError} from '@/lib/i18n/apiErrors';
import {tabInside} from '@/lib/tabInside';
import {setAccountAccess} from '@/lib/teamApi';
import {Notice} from '../ui/afya';

/** One account, as it was when its button was pressed. */
export interface AccessChange {
  /** The account's id (`users.id`). */
  userId: string;
  kind: 'ADMIN' | 'PATIENT';
  /** "editor@example.org · Content Admin", or the patient's name and number. */
  what: string;
  /** Switch it on, or off. */
  on: boolean;
  openBookings?: number;
}
const REASON_MAX=1000;

/**
 * Switches the account of an Admin or a Patient off or on (product owner,
 * 2026-12-28). The reason is kept, and the password is asked for every time.
 * Mount it for one account and unmount it on `onClose`.
 */
export function AccountAccessDialog({change,onClose,onChanged}:{change:AccessChange;onClose:()=>void;onChanged:()=>void}){
  const [reason,setReason]=useState('');const [password,setPassword]=useState('');const [error,setError]=useState('');const [busy,setBusy]=useState(false);
  const sending=useRef(false);const first=useRef<HTMLTextAreaElement>(null);const secret=useRef<HTMLInputElement>(null);
  // The keyboard starts in the first field and goes back to the pressed button.
  useEffect(()=>{
    if(typeof document==='undefined')return;
    const before=document.activeElement as HTMLElement|null;
    first.current?.focus();
    return()=>before?.focus?.();
  },[]);
  const {on,kind}=change;const admin=kind==='ADMIN';const booked=on?0:change.openBookings??0;
  const ready=reason.trim().length>0&&password.length>0&&password.length<=128;
  const title=admin?tr(on?'access.adminOnTitle':'access.adminOffTitle'):tr(on?'access.accountOnTitle':'access.accountOffTitle');
  const effects=on?[tr('access.canSignIn')]
    :admin?[tr('access.signedOut'),tr('access.workKept'),tr('access.again')]
    :[tr('access.signedOut'),tr('access.noMessages'),tr('access.nothingDeleted')];

  async function submit(e:FormEvent){
    e.preventDefault();
    // The ref also stops a second press that arrives before the screen updates.
    if(!ready||sending.current)return;
    sending.current=true;setBusy(true);setError('');
    try{await setAccountAccess(change.userId,on,reason.trim(),password);onChanged();onClose();}
    catch(err){
      const {status}=parseApiError(err);
      setError(status===403?tr('stepUp.wrong'):status===429?tr('stepUp.locked'):status?apiErrorMessage(err,tr('access.failed')):tr('access.failed'));
      setPassword('');secret.current?.focus();
    }finally{sending.current=false;setBusy(false);}
  }

  return <div className="admin-modal-backdrop" tabIndex={-1} onKeyDown={e=>{if(e.key==='Escape'&&!busy)onClose();else tabInside(e);}}>
    <section role="dialog" aria-modal="true" aria-labelledby="access-title" aria-describedby="access-what" className="admin-modal-card" style={{maxWidth:500,padding:0}}>
      <form onSubmit={submit} noValidate>
        <div className="afya-modal-head" style={{justifyContent:'flex-start'}}>
          <span aria-hidden style={{display:'grid',placeItems:'center',width:36,height:36,borderRadius:10,background:on?'var(--afya-green-soft)':'var(--afya-danger-bg)',color:on?'var(--afya-green)':'var(--afya-danger-fg)',flexShrink:0}}><Power size={20}/></span>
          <div style={{minWidth:0}}>
            <div id="access-title" role="heading" aria-level={2} className="afya-modal-title">{title}</div>
            <div id="access-what" className="afya-modal-sub" style={{overflowWrap:'anywhere'}}>{change.what}</div>
          </div>
        </div>
        <div style={{padding:'18px 22px'}}>
          {booked>0&&<div style={{marginBottom:14}}><Notice title={booked===1?tr('access.bookedOne'):tr('access.bookedMany',{count:booked})}>{tr(booked===1?'access.bookedOneStays':'access.bookedManyStay')}</Notice></div>}
          <ul style={{margin:'0 0 14px',paddingLeft:18,fontSize:13.5,lineHeight:1.5,listStyle:'disc'}}>{effects.map(e=><li key={e} style={{margin:'5px 0'}}>{e}</li>)}</ul>
          <div className="afya-form">
            <label htmlFor="access-reason">{tr('access.reason')}</label>
            <textarea ref={first} id="access-reason" rows={2} maxLength={REASON_MAX} value={reason} disabled={busy} onChange={e=>{setReason(e.target.value);setError('');}}/>
          </div>
          <label className="afya-search" style={{width:'100%',marginTop:12}}>
            <KeyRound size={16} color="var(--afya-faint)" aria-hidden/>
            <input ref={secret} type="password" aria-label={tr('stepUp.password')} placeholder={tr('stepUp.password')} autoComplete="current-password" maxLength={128} value={password} onChange={e=>{setPassword(e.target.value);setError('');}}/>
          </label>
          {error&&<div className="afya-login-error" role="alert" style={{marginTop:12}}>{error}</div>}
        </div>
        <div className="afya-modal-foot">
          <button type="button" className="afya-btn-secondary" disabled={busy} onClick={onClose}>{tr('common.cancel')}</button>
          <button type="submit" className={on?'afya-btn-primary':'afya-btn-danger'} disabled={!ready||busy}><Power size={16} aria-hidden/>{busy?tr('ui2.working'):admin?tr(on?'access.on':'access.off'):tr(on?'access.onAccount':'access.offAccount')}</button>
        </div>
      </form>
    </section>
  </div>;
}
