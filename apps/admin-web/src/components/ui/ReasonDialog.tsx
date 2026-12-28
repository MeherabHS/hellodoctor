// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect,useRef,useState,type FormEvent} from 'react';
import {XCircle} from 'lucide-react';
import {tr} from '@/lib/i18n';
import {apiErrorMessage} from '@/lib/i18n/apiErrors';
import {tabInside} from '@/lib/tabInside';

/** One decision that needs a reason, as it was when its button was pressed. */
export interface ReasonRequest {
  title: string;
  /** Whom or what it is about. */
  what: string;
  /** What happens, one line each. */
  effects: string[];
  /** Above the text field: who reads the reason. */
  label: string;
  action: string;
  /** The button that changes nothing; "Cancel" unless given. */
  back?: string;
  /** The fewest letters the server accepts. */
  min?: number;
  /** When the server gives no reason of its own. */
  failed: string;
  run: (reason: string) => Promise<unknown>;
}
const REASON_MAX=300;

/** Asks for the reason, then does it. Mount it for one decision and unmount it on `onClose`. */
export function ReasonDialog({request,onClose}:{request:ReasonRequest;onClose:()=>void}){
  const [reason,setReason]=useState('');const [error,setError]=useState('');const [busy,setBusy]=useState(false);
  const sending=useRef(false);const field=useRef<HTMLTextAreaElement>(null);
  // The keyboard starts in the field and goes back to the pressed button.
  useEffect(()=>{
    if(typeof document==='undefined')return;
    const before=document.activeElement as HTMLElement|null;
    field.current?.focus();
    return()=>before?.focus?.();
  },[]);
  const min=request.min??1;

  async function submit(e:FormEvent){
    e.preventDefault();
    // The ref also stops a second press that arrives before the screen updates.
    const text=reason.trim();
    if(!text||sending.current)return;
    if([...text].length<min){setError(tr('names.reasonShort',{min}));field.current?.focus();return;}
    sending.current=true;setBusy(true);setError('');
    try{await request.run(text);onClose();}
    catch(err){setError(apiErrorMessage(err,request.failed));field.current?.focus();}
    finally{sending.current=false;setBusy(false);}
  }

  return <div className="admin-modal-backdrop" tabIndex={-1} onKeyDown={e=>{if(e.key==='Escape'&&!busy)onClose();else tabInside(e);}}>
    <section role="dialog" aria-modal="true" aria-labelledby="reason-title" aria-describedby="reason-what" className="admin-modal-card" style={{maxWidth:500,padding:0}}>
      <form onSubmit={submit} noValidate>
        <div className="afya-modal-head" style={{justifyContent:'flex-start'}}>
          <span aria-hidden style={{display:'grid',placeItems:'center',width:36,height:36,borderRadius:10,background:'var(--afya-danger-bg)',color:'var(--afya-danger-fg)',flexShrink:0}}><XCircle size={20}/></span>
          <div style={{minWidth:0}}>
            <div id="reason-title" role="heading" aria-level={2} className="afya-modal-title">{request.title}</div>
            <div id="reason-what" className="afya-modal-sub" style={{overflowWrap:'anywhere'}}>{request.what}</div>
          </div>
        </div>
        <div style={{padding:'18px 22px'}}>
          <ul style={{margin:'0 0 14px',paddingLeft:18,fontSize:13.5,lineHeight:1.5,listStyle:'disc'}}>{request.effects.map(e=><li key={e} style={{margin:'5px 0'}}>{e}</li>)}</ul>
          <div className="afya-form">
            <label htmlFor="reason-text">{request.label}</label>
            <textarea ref={field} id="reason-text" rows={2} maxLength={REASON_MAX} value={reason} readOnly={busy} onChange={e=>{setReason(e.target.value);setError('');}}/>
          </div>
          {error&&<div className="afya-login-error" role="alert" style={{marginTop:12}}>{error}</div>}
        </div>
        <div className="afya-modal-foot">
          <button type="button" className="afya-btn-secondary" disabled={busy} onClick={onClose}>{request.back??tr('common.cancel')}</button>
          <button type="submit" className="afya-btn-danger" disabled={!reason.trim()||busy}><XCircle size={16} aria-hidden/>{busy?tr('ui2.working'):request.action}</button>
        </div>
      </form>
    </section>
  </div>;
}
