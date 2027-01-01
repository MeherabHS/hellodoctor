// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { useEffect, useRef, useState } from 'react';
import { api, ApiError, errorText, post, runtimeGeneration, uploadPrescription } from '../lib/client';
import { compressRxPhoto, RX_PAGE_MAX_BYTES } from '../lib/rx-compression';
import { arrivedPage, uploadPrescriptionPages } from '../lib/rx-upload';
import { Appointment, Profile, RecordDto, RxPage, rxBlockedReason, rxClosesAt, rxClosingSoon, rxCorrectable, rxHoursLeft } from '../lib/contracts';
import { Avatar, Badge, PageHeader, State, demographics } from './Common';
import { Icon } from './Icons';
import { ClinicalAction, date, time } from './Queue';

export function Rx({profile,appointments,appointment,pages,setPages,select,action,complete,back,history}:{profile:Profile;appointments:Appointment[];appointment:Appointment|null;pages:RxPage[];setPages:(pages:RxPage[])=>void;select:(a:Appointment)=>void;action:ClinicalAction;complete:()=>void;back:()=>void;history?:()=>void}) {
  // Deadlines tick without a reload.
  const [,setTick]=useState(0);useEffect(()=>{const id=window.setInterval(()=>setTick(t=>t+1),60000);return()=>window.clearInterval(id);},[]);
  const picker=useRef<HTMLInputElement>(null);const [busy,setBusy]=useState(false);const [preparing,setPreparing]=useState('');const [error,setError]=useState('');const [notes,setNotes]=useState('');const [arrived,setArrived]=useState('');const [checking,setChecking]=useState(false);const [focused,setFocused]=useState(0);const lock=useRef(false);const preparingLock=useRef(false);const pageRef=useRef(pages);pageRef.current=pages;
  const mounted=useRef(true);const contextRef=useRef(appointment?.id);contextRef.current=appointment?.id;
  useEffect(()=>{mounted.current=true;return()=>{mounted.current=false;};},[]);
  useEffect(()=>{setNotes('');setError('');setArrived('');setFocused(0);},[appointment?.id]);
  async function add(files:File[]){
    if(preparingLock.current||lock.current||!files.length)return;
    if(!appointment){setError('Select a consultation first.');return;}
    if(files.length+pageRef.current.length>5){setError('A prescription supports at most five pages.');return;}
    const version=runtimeGeneration();const appointmentId=appointment.id;
    const isCurrent=()=>mounted.current&&version===runtimeGeneration()&&contextRef.current===appointmentId;
    preparingLock.current=true;setError('');
    try {
      for(let index=0;index<files.length;index++){
        if(!isCurrent())break;
        setPreparing(`Compressing photo ${index+1} of ${files.length} to 600 KB or less...`);
        try {
          const file=await compressRxPhoto(files[index],isCurrent);
          if(!isCurrent())break;
          const next:RxPage={key:crypto.randomUUID(),file,preview:URL.createObjectURL(file),state:'LOCAL',requestKey:crypto.randomUUID(),originalBytes:files[index].size};
          pageRef.current=[...pageRef.current,next];setPages(pageRef.current);
        } catch(e){if(isCurrent()&&!(e instanceof DOMException&&e.name==='AbortError'))setError(`Photo ${index+1}: ${e instanceof Error?e.message:'Unable to prepare this photo. Choose another image.'}`);}
      }
    } finally {preparingLock.current=false;if(mounted.current)setPreparing('');}
  }
  async function base64(file:File):Promise<string>{return new Promise((resolve,reject)=>{const reader=new FileReader();reader.onload=()=>resolve(String(reader.result).split(',')[1]);reader.onerror=()=>reject(new Error('Unable to read image'));reader.readAsDataURL(file);});}
  async function storedPages(id:string){try{return (await api<RecordDto[]>(`consultations/${id}/prescription`)).map(p=>String(p.id));}catch{return undefined;}}
  async function upload(only?:string){
    if(!appointment||lock.current||preparingLock.current)return;lock.current=true;setBusy(true);setError('');setArrived('');
    const version=runtimeGeneration();
    try {
      // Noted once per page, before it leaves for the first time: see remove().
      if(pageRef.current.some(p=>p.state==='LOCAL')){
        const stored=await storedPages(appointment.id);if(version!==runtimeGeneration())return;
        pageRef.current=pageRef.current.map(p=>p.state==='LOCAL'?{...p,storedBefore:stored}:p);setPages(pageRef.current);
      }
      await uploadPrescriptionPages(pageRef.current,notes,only,async (page,progress)=>{if(page.file.size>RX_PAGE_MAX_BYTES)throw new ApiError(422,'PHOTO_TOO_LARGE','This photo exceeds 600 KB. Remove it and select it again to compress.');const image=await base64(page.file);if(version!==runtimeGeneration())throw new DOMException('Session changed','AbortError');return uploadPrescription<RecordDto>(appointment.id,{base64_photo:image,doctor_notes:page.uploadNotes,mime_type:page.file.type},page.requestKey,progress);},setPages,()=>version===runtimeGeneration(),errorText);
    } catch(e){if(!(e instanceof DOMException&&e.name==='AbortError'))setError(errorText(e));} finally {lock.current=false;setBusy(false);}
  }
  // A page that says "Failed" may have reached the patient with only its answer lost. Taking it off this
  // screen then sent the patient two pages, the wrong one included (EC-09), so the server is asked first.
  async function remove(page:RxPage){
    if(!appointment||busy||lock.current||preparingLock.current||page.state==='UPLOADED')return;setError('');setArrived('');
    if(page.unsure){
      const version=runtimeGeneration();const number=pages.indexOf(page)+1;
      lock.current=true;setBusy(true);setChecking(true);
      const stored=await storedPages(appointment.id);
      lock.current=false;setBusy(false);setChecking(false);
      if(version!==runtimeGeneration()||contextRef.current!==appointment.id)return;
      const id=arrivedPage(page,pageRef.current,stored);
      if(id===null){setError(`Page ${number} may have reached the patient. Press Retry: the same page is never sent twice.`);return;}
      if(id){
        pageRef.current=pageRef.current.map(p=>p.key===page.key?{...p,state:'UPLOADED' as const,error:undefined,documentId:id}:p);setPages(pageRef.current);
        setArrived(`Page ${number} was already sent: it reached ${appointment.patient_display_name} before the connection was lost, so it cannot be removed. If it is the wrong page, add the right one and send it. Then complete the consultation and add a correction note.`);
        return;
      }
    }
    URL.revokeObjectURL(page.preview);setPages(pageRef.current.filter(p=>p.key!==page.key));setFocused(0);
  }
  // Only a started consultation, or a completed one inside its 24-hour
  // window, takes a prescription (the server refuses the rest).
  const blocked=appointment?rxBlockedReason(appointment):'';
  const disabled=busy||!!preparing||!!blocked;
  const allUploaded=pages.length>0&&pages.every(p=>p.state==='UPLOADED');
  const chosen=pages[focused]??pages[0];
  const stateTone:Record<RxPage['state'],'slate'|'blue'|'green'|'red'>={LOCAL:'slate',UPLOADING:'blue',UPLOADED:'green',FAILED:'red'};
  const stateLabel:Record<RxPage['state'],string>={LOCAL:'Ready to send',UPLOADING:'Uploading',UPLOADED:'Sent',FAILED:'Failed'};
  return <section id="webRxWorkspace" className="am-stack" style={{gap:22}}>
    <PageHeader title="Prescription (Rx)" subtitle="Photograph or scan your handwritten prescription and send it to the patient after the consultation. 1 to 5 pages, each compressed to 600 KB or less." back={{label:'Consultation room',onClick:back}}>
      <Badge tone="green">{pages.length}/5 pages</Badge>
    </PageHeader>
    <div className="am-grid main-side" style={{alignItems:'start'}}>
      <section className="am-card">
        <div className="am-card-head"><h2><Icon name="upload"/>Prescription pages</h2><button className="am-btn primary sm" aria-describedby="rxUploadHelp" disabled={disabled||!appointment||pages.length>=5} onClick={()=>picker.current?.click()}><Icon name="plus" size={15}/>Add photo</button></div>
        <div className="am-card-body am-stack">
          <input id="rxPhotoFileInput" type="file" ref={picker} hidden multiple accept="image/jpeg,image/png,image/webp" disabled={disabled||!appointment||pages.length>=5} onChange={e=>{void add(Array.from(e.target.files??[]));e.target.value='';}}/>
          {!appointment&&appointments.length>0&&<div className="am-stack" style={{gap:8}}><span className="am-label">Who is this prescription for?</span>
            {appointments.map(a=>{const left=a.status==='COMPLETED'?rxHoursLeft(a):null;return <div key={a.id} className="am-file"><Avatar name={a.patient_display_name}/><span className="am-grow"><strong className="am-strong" style={{display:'block'}}>{a.patient_display_name}</strong><span className="am-faint">{[demographics(a),`${date(a.start_time)}, ${time(a.start_time)}`].filter(Boolean).join(' · ')}</span></span>{left!=null&&<Badge tone="amber">{left<=1?'Less than an hour left':`${left} h left`}</Badge>}<button className="am-btn primary sm" disabled={disabled} onClick={()=>select(a)}>Choose</button></div>;})}</div>}
          {!pages.length&&(appointment||!appointments.length)&&<button type="button" className="am-dropzone" style={{cursor:appointment?'pointer':'not-allowed'}} disabled={disabled||!appointment} onClick={()=>picker.current?.click()}><Icon name="camera" size={34}/><strong>Choose prescription photos</strong><span id="rxUploadHelp">{blocked||(!appointment?(appointments.length?'Select a consultation first.':'No completed consultation is awaiting a prescription.'):'JPEG, PNG or WebP, up to 10 MB each. They are compressed automatically before sending.')}</span></button>}
          {preparing&&<div role="status" className="am-stack" style={{gap:6}}><progress className="am-meter" aria-label="Compressing prescription photos"/><span className="am-faint">{preparing}</span></div>}
          {chosen&&<img src={chosen.preview} className="am-rx-preview" alt={`Handwritten prescription page ${focused+1}`}/>}
          {pages.length>0&&<div className="am-rx-grid">{pages.map((p,index)=><figure key={p.key} className="am-rx-page" style={{margin:0,borderColor:index===focused?'var(--am-green)':undefined}}>
            <button className="am-rx-thumb" aria-label={`Preview prescription page ${index+1}`} onClick={()=>setFocused(index)}><img src={p.preview} alt={`Prescription page ${index+1}`}/></button>
            <figcaption>
              <div className="am-row between"><strong className="am-strong">Page {index+1}</strong><Badge tone={stateTone[p.state]}>{p.state==='UPLOADED'?'Server confirmed':stateLabel[p.state]}</Badge></div>
              <span className="am-faint">{Math.ceil(p.file.size/1024)} KB of 600 KB{p.originalBytes!==undefined&&` · was ${Math.ceil(p.originalBytes/1024)} KB`}</span>
              {p.state==='UPLOADING'&&<><progress className="am-meter" max={100} value={p.uploadProgress==null?undefined:p.uploadProgress*100} aria-label={`Uploading prescription page ${index+1}`}/><span className="am-faint" role="status">{p.uploadProgress==null?'Preparing upload…':p.uploadProgress>=1?'Waiting for server confirmation…':`${Math.floor(p.uploadProgress*100)}% sent`}</span></>}
              {p.error&&<p role="alert" className="am-error-text">{p.error}</p>}
              <div className="am-row" style={{gap:6}}>{p.state==='FAILED'&&<button className="am-btn soft sm" disabled={disabled} onClick={()=>void upload(p.key)}>Retry</button>}{p.state!=='UPLOADED'&&<button className="am-btn danger sm" disabled={disabled} onClick={()=>void remove(p)}><Icon name="trash" size={14}/>Remove</button>}</div>
            </figcaption>
          </figure>)}</div>}
          {arrived&&<div className="am-callout" role="status"><Icon name="checkCircle"/><span>{arrived}</span></div>}
          <State error={error}/>
        </div>
      </section>
      <div className="am-stack" style={{gap:18}}>
        <section className="am-card">
          <div className="am-card-head"><h2><Icon name="user"/>Consultation</h2></div>
          <div className="am-card-body am-stack">
            <label className="am-field"><span>Prescription for</span><select className="am-select" aria-label="Prescription consultation" value={appointment?.id??''} disabled={disabled} onChange={e=>{const a=appointments.find(row=>row.id===e.target.value);if(a)select(a);}}><option value="" disabled>Select a consultation</option>{appointment&&!appointments.some(a=>a.id===appointment.id)&&<option value={appointment.id} disabled>{appointment.patient_display_name} · {appointment.appointment_number}</option>}{appointments.map(a=>{const left=a.status==='COMPLETED'?rxHoursLeft(a):null;return <option key={a.id} value={a.id}>{a.patient_display_name} · {a.appointment_number}{left!=null?` · Completed, ${left<=1?'< 1':left} h left`:''}</option>;})}</select></label>
            <span className="am-faint">Completed consultations awaiting a prescription are listed for 24 hours. An ongoing consultation is prescribed from its consultation room.</span>
            {blocked&&<div className="am-callout" role="status"><Icon name="lock"/><span>{blocked}</span></div>}
            {appointment&&rxClosingSoon(appointment)&&<div className="am-callout" role="alert"><Icon name="clock"/><span><strong>Less than an hour left.</strong> Send all pages now: the server refuses pages after {time(new Date(rxClosesAt(appointment) ?? 0).toISOString())}.</span></div>}
            {appointment&&rxCorrectable(appointment)&&<RxCorrection appointment={appointment}/>}
            {history&&<button className="am-btn ghost sm" onClick={history}><Icon name="history" size={15}/>Past prescriptions</button>}
            {appointment&&<div className="am-person"><Avatar name={appointment.patient_display_name}/><div><strong>{appointment.patient_display_name}</strong><span>{[demographics(appointment),`${date(appointment.start_time)}, ${time(appointment.start_time)}`].filter(Boolean).join(' · ')}</span></div></div>}
            <div className="am-row"><button className="am-btn ghost sm" disabled={!appointment} onClick={()=>appointment&&action('history',appointment)}><Icon name="history" size={15}/>History</button><button className="am-btn ghost sm" disabled={!appointment} onClick={()=>appointment&&action('documents',appointment)}><Icon name="file" size={15}/>Documents</button></div>
            <div className="am-callout" style={{padding:'10px 12px'}}><Icon name="stethoscope"/><span><strong>{profile.full_name}</strong><br/><span className="am-faint">{[profile.qualifications.join(', '),`KMPDC ${profile.license_number}`].filter(Boolean).join(' · ')}</span></span></div>
          </div>
        </section>
        <section className="am-card">
          <div className="am-card-head"><h2><Icon name="send"/>Send to patient</h2></div>
          <div className="am-card-body am-stack">
            <label className="am-field"><span>Advice for the patient (optional)</span><textarea className="am-textarea" id="docAdviceInput" rows={4} value={notes} maxLength={4000} disabled={disabled||allUploaded} placeholder="For example: take after meals, return if symptoms persist." onChange={e=>setNotes(e.target.value)}/></label>
            {/* Advice travels with a page: once all are sent, more words would go nowhere (edge cases 2027-01-01, EC-06). */}
            {allUploaded&&<span className="am-faint">Advice goes with a page, and all pages are sent. To say more, complete the consultation and then add a correction note.</span>}
            <button id="btnSendCapturedRx" className="am-btn primary block lg" disabled={disabled||!appointment||!pages.length||allUploaded} onClick={()=>void upload()}><Icon name="send" size={17}/>{checking?'Checking…':busy?'Sending prescription…':preparing?'Preparing photos…':allUploaded?'All pages sent':'Send prescription'}</button>
            {allUploaded&&<div className="am-callout" role="status"><Icon name="checkCircle"/><span><strong>Prescription sent.</strong> Complete the consultation to record its outcome.</span></div>}
            <button className="am-btn ghost block" disabled={disabled||!appointment} onClick={complete}><Icon name="checkCircle" size={16}/>{allUploaded?'Complete consultation':'Complete without prescription / other outcome'}</button>
          </div>
        </section>
      </div>
    </div>
  </section>;
}

/** A sent prescription is final; the doctor adds a correction note the
 * patient sees in Health Records and is notified about (2026-11-24). */
function RxCorrection({appointment}:{appointment:Appointment}) {
  const [note,setNote]=useState('');const [busy,setBusy]=useState(false);const [error,setError]=useState('');const [sent,setSent]=useState(false);
  useEffect(()=>{setNote('');setError('');setSent(false);},[appointment.id]);
  async function send(){
    const text=note.trim();if(text.length<3||busy)return;setBusy(true);setError('');
    try{await post(`consultations/${appointment.id}/prescription/corrections`,{note:text});setSent(true);setNote('');}catch(e){setError(errorText(e));}finally{setBusy(false);}
  }
  return <div className="am-stack" style={{gap:8}}>
    <label className="am-field"><span>Correction note for the patient</span><textarea className="am-textarea" rows={3} maxLength={1000} value={note} disabled={busy} placeholder="For example: take the tablets twice a day, not three times." onChange={e=>setNote(e.target.value)}/></label>
    <span className="am-faint">The prescription cannot be changed. The note is shown to the patient with it and they are notified.</span>
    <button className="am-btn soft" disabled={busy||note.trim().length<3} onClick={()=>void send()}><Icon name="send" size={15}/>{busy?'Sending note…':'Send correction note'}</button>
    {sent&&<div className="am-callout" role="status"><Icon name="checkCircle"/><span>Note sent to the patient.</span></div>}
    <State error={error}/>
  </div>;
}
