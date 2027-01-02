// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect,useRef,useState,type FormEvent,type ReactNode} from 'react';
import {Download,KeyRound,Trash2} from 'lucide-react';
import {tr} from '@/lib/i18n';
import {tabInside} from '@/lib/tabInside';
import {parseApiError} from '@/lib/i18n/apiErrors';

/** One file with people's details, as it was asked for when its button was pressed. */
export interface ExportRequest {
  title: string;
  /** "Patients Directory", or the person's name. */
  what: string;
  filters?: string;
  /** The confirm button's text, normally and while the file is being made. */
  action: string;
  busyAction: string;
  /** What can be chosen about the file, above the password. */
  choices?: ReactNode;
  /** False while nothing can be made with these choices. */
  ready?: boolean;
  /** Reads what goes into the file before the password is sent; answers why there can be none. */
  prepare?: () => Promise<string | null>;
  /** Sends the password to the server, which checks it and writes the audit row. */
  authorize: (password: string) => Promise<void>;
  /** Loads and saves the file. Only called after `authorize` succeeded. */
  save: () => Promise<void>;
  /** Set when a patient's data is deleted, not downloaded: its own words. */
  erase?: { care: string; failed: string };
}

/**
 * Asks for the Admin's own password before a file with people's details is
 * made (product owner, 2026-12-26): every file, every time. The 2-minute
 * unlock of StepUpDialog does not count here. Deleting a patient's data asks
 * the same way (product owner, 2026-12-28). Mount it for one request and
 * unmount it on `onClose`: the typed password then goes with it.
 */
export function ExportPasswordDialog({request,onClose}:{request:ExportRequest;onClose:()=>void}){
  const [password,setPassword]=useState('');const [error,setError]=useState('');const [busy,setBusy]=useState(false);
  const sending=useRef(false);const input=useRef<HTMLInputElement>(null);
  // The keyboard starts in the field and goes back to the pressed button.
  useEffect(()=>{
    if(typeof document==='undefined')return;
    const before=document.activeElement as HTMLElement|null;
    input.current?.focus();
    return()=>before?.focus?.();
  },[]);

  async function submit(e:FormEvent){
    e.preventDefault();
    // The ref also stops a second press that arrives before the screen updates.
    if(!password||password.length>128||request.ready===false||sending.current)return;
    sending.current=true;setBusy(true);setError('');
    let prepared=!request.prepare;let recorded=false;
    try{
      const problem=await request.prepare?.();
      if(problem){setError(problem);return;}
      prepared=true;
      await request.authorize(password);
      recorded=true;setPassword('');
      await request.save();
      onClose();
    }catch(err){
      const {status,code}=parseApiError(err);
      setError(recorded||!prepared?tr('directoryPdf.notMade'):status===403?tr('stepUp.wrong'):status===429?tr('stepUp.locked')
        :code==='RESOURCE_NOT_FOUND'?tr('directoryPdf.gone'):request.erase?.failed??tr('directoryPdf.notRecorded'));
      setPassword('');input.current?.focus();
    }finally{sending.current=false;setBusy(false);}
  }

  const Icon=request.erase?Trash2:Download;
  return <div className="admin-modal-backdrop" tabIndex={-1} onKeyDown={e=>{if(e.key==='Escape'&&!busy)onClose();else tabInside(e);}}>
    <section role="dialog" aria-modal="true" aria-labelledby="export-password-title" aria-describedby="export-password-what" className="admin-modal-card" style={{maxWidth:460,padding:0}}>
      <form onSubmit={submit} noValidate>
        <div className="afya-modal-head" style={{justifyContent:'flex-start'}}>
          <span aria-hidden style={{display:'grid',placeItems:'center',width:36,height:36,borderRadius:10,background:'var(--afya-green-soft)',color:'var(--afya-green-ink)',flexShrink:0}}><Icon size={20}/></span>
          <div style={{minWidth:0}}>
            <div id="export-password-title" role="heading" aria-level={2} className="afya-modal-title">{request.title}</div>
            <div id="export-password-what" className="afya-modal-sub" style={{overflowWrap:'anywhere'}}>{request.what}</div>
          </div>
        </div>
        <div style={{padding:'18px 22px'}}>
          {request.filters&&<div style={{fontSize:13.5,marginBottom:14,overflowWrap:'anywhere'}}><strong>{tr('directoryPdf.chosen')}:</strong> {request.filters}</div>}
          {request.choices&&<fieldset disabled={busy} style={{border:0,margin:0,padding:0,minWidth:0}}>{request.choices}</fieldset>}
          <label className="afya-search" style={{width:'100%'}}>
            <KeyRound size={16} color="var(--afya-faint)" aria-hidden/>
            <input ref={input} type="password" aria-label={tr('stepUp.password')} placeholder={tr('stepUp.password')} autoComplete="current-password" maxLength={128} value={password} onChange={e=>{setPassword(e.target.value);setError('');}}/>
          </label>
          {error&&<div className="afya-login-error" role="alert" style={{marginTop:12}}>{error}</div>}
          <div className="afya-stat-note" style={{marginTop:12,color:'var(--afya-muted)'}}>{request.erase?.care??tr('directoryPdf.care')}</div>
        </div>
        <div className="afya-modal-foot">
          <button type="button" className="afya-btn-secondary" disabled={busy} onClick={onClose}>{tr('stepUp.cancel')}</button>
          <button type="submit" className="afya-btn-primary" disabled={!password||busy||request.ready===false}><Icon size={16} aria-hidden/>{busy?request.busyAction:request.action}</button>
        </div>
      </form>
    </section>
  </div>;
}
