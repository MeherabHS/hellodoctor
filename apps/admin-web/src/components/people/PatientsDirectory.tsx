// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr, currentLocale } from '@/lib/i18n';
import {ActiveIcon, ChatIcon, CrowdIcon, VideoCallIcon} from '@/components/ui/smartIcons';
import {useState} from 'react';
import {Activity,Eye} from 'lucide-react';
import type {PatientRecordItem} from '../../data/adminStore';
import {backendPatientToStoreItem} from '../../lib/adminProjection';
import {getPatientDirectory,patientFile,type AdminPatient} from '../../lib/api';
import {DIRECTORY_PAGE,useDirectory} from '../../lib/useDirectory';
import {patientsReport} from '../../lib/directoryPdf';
import {Chip,EmptyState,LoadFailed,PageHead,Pagination,SearchField,StatTile,eatDate,type ChipTone} from '../ui/afya';
import {DirectoryPdfButton} from './DirectoryPdfButton';
import type {DirectoryPdf} from './DirectoryPdfDialog';

/**
 * People & Care → Patients Directory (docs/design/admin, People & Care board,
 * panel 1). Shows only identity, demographics and visit activity: patient
 * medical conditions are never shown anywhere in Admin (product owner,
 * 2026-11-14).
 */
const DAY=86_400_000;
export const ACTIVE_WINDOW_DAYS=30;

export function ageFrom(dob:string|null|undefined,now=Date.now()):number|null{
  if(!dob)return null;const d=new Date(dob);if(!Number.isFinite(d.getTime()))return null;
  const n=new Date(now);let age=n.getUTCFullYear()-d.getUTCFullYear();
  if(n.getUTCMonth()<d.getUTCMonth()||(n.getUTCMonth()===d.getUTCMonth()&&n.getUTCDate()<d.getUTCDate()))age--;
  return age>=0&&age<130?age:null;
}
const GENDER_SW:Record<string,string>={MALE:'Mwanaume',FEMALE:'Mwanamke',OTHER:'Nyingine',PREFER_NOT_TO_SAY:'Hapendi kusema'};
export const genderLabel=(g:string|null|undefined)=>{
  if(!g)return '—';
  if(currentLocale()==='sw'&&GENDER_SW[g.toUpperCase()])return GENDER_SW[g.toUpperCase()];
  return g.charAt(0)+g.slice(1).toLowerCase().replace(/_/g,' ');
};
type Activity='active'|'inactive'|'none';
export function activityOf(p:PatientRecordItem,now=Date.now()):Activity{
  if(!p.lastConsultAt)return 'none';
  return now-new Date(p.lastConsultAt).getTime()<=ACTIVE_WINDOW_DAYS*DAY?'active':'inactive';
}
export const ACTIVITY_CHIP:Record<Activity,{tone:ChipTone;label:string}>={
  active:{tone:'success',get label(){return tr('ui.active')}},inactive:{tone:'neutral',get label(){return tr('ui.noRecentVisit')}},none:{tone:'info',get label(){return tr('ui.noVisitsYet')}},
};
const AGE_GROUPS=[{id:'u18',get label(){return tr('ui.under18')},min:0,max:17},{id:'18-24',label:'18–24',min:18,max:24},{id:'25-34',label:'25–34',min:25,max:34},{id:'35-49',label:'35–49',min:35,max:49},{id:'50+',get label(){return tr('ui.n50AndOver')},min:50,max:200}];

export function initialsOf(name:string){return name.split(/\s+/).filter(Boolean).map(w=>w[0]).join('').slice(0,2).toUpperCase()||'P';}

/** `topSearch` is the header's search box; it narrows the list together with
 *  the page's own search (bug audit AW-11: it used to do nothing here). */
export function PatientsDirectory({onOpen,topSearch='',madeBy,round}:{onOpen:(patient:PatientRecordItem)=>void;topSearch?:string;madeBy?:string|null;round?:number}){
  const [search,setSearch]=useState('');const [gender,setGender]=useState('');const [ageGroup,setAgeGroup]=useState('');const [activity,setActivity]=useState<''|Activity>('');
  // Activity is judged against the time the directory was opened.
  const [now]=useState(()=>Date.now());
  const ages=AGE_GROUPS.find(a=>a.id===ageGroup);
  const query={q:`${topSearch} ${search}`.trim(),gender,age_from:ages?.min,age_to:ages?.max,activity};
  const list=useDirectory(getPatientDirectory,query,round);
  const {totals}=list;
  const page=list.people.map((p,i)=>backendPatientToStoreItem(p,list.offset+i));
  const value=(n:number|undefined)=>n??'—';
  // For the PDF: the age, never the date of birth.
  const line=(row:AdminPatient,i:number)=>{const p=backendPatientToStoreItem(row,i);const state=activityOf(p,now);return {name:p.name,id:p.id,age:ageFrom(p.dateOfBirth,now),gender:genderLabel(p.gender),
    consultations:p.consultationsCount??0,video:p.videoVisits??0,chat:p.chatSessions??0,lastVisit:eatDate(p.lastConsultAt),active:state==='active',status:ACTIVITY_CHIP[state]};};
  const pdf:DirectoryPdf={title:tr('ui.patientsDirectory'),newest:'directoryPdf.newestVisit',
    filters:[[tr('directoryPdf.topSearch'),topSearch],[tr('common.search'),search],[tr('ui.gender'),gender&&genderLabel(gender)],[tr('ui.ageGroup'),ages?.label],[tr('ui.status'),activity&&ACTIVITY_CHIP[activity].label]],
    letters:()=>patientFile.letters(query),
    report:async(asked,filters)=>patientsReport((await patientFile.people({...query,...asked})).map(line),filters,ACTIVE_WINDOW_DAYS)};

  return <div className="afya-stack">
    <PageHead title={tr('ui.patientsDirectory')} subtitle={tr('ui4.findPatientsAndReviewTheirVisit')} actions={<DirectoryPdfButton count={totals?.matching??0} madeBy={madeBy} pdf={pdf}/>}/>
    <div className="afya-stat-grid">
      <StatTile icon={CrowdIcon} tone="green" value={value(totals?.patients)} label={tr('ui.totalPatients')}/>
      <StatTile icon={ActiveIcon} tone="green" value={value(totals?.active)} label={tr('tpl.activeLastDays', { days: ACTIVE_WINDOW_DAYS })}/>
      <StatTile icon={VideoCallIcon} tone="blue" value={value(totals?.video)} label={tr('ui.videoConsultations')}/>
      <StatTile icon={ChatIcon} tone="purple" value={value(totals?.chat)} label={tr('ui.chatConsultations')}/>
    </div>
    <section className="admin-card">
      <div className="afya-filter-bar">
        <SearchField label={tr('ui.searchPatients')} placeholder={tr('ui.searchPatientsByNameOrPatient')} maxLength={150} value={search} onChange={setSearch}/>
        <select className="afya-select" aria-label={tr('ui.gender')} value={gender} onChange={e=>setGender(e.target.value)}><option value="">{tr('ui.allGenders')}</option>{totals?.genders.map(g=><option key={g} value={g}>{genderLabel(g)}</option>)}</select>
        <select className="afya-select" aria-label={tr('ui.ageGroup')} value={ageGroup} onChange={e=>setAgeGroup(e.target.value)}><option value="">{tr('ui.allAgeGroups')}</option>{AGE_GROUPS.map(a=><option key={a.id} value={a.id}>{a.label}</option>)}</select>
        <select className="afya-select" aria-label={tr('ui.activity')} value={activity} onChange={e=>setActivity(e.target.value as ''|Activity)}><option value="">{tr('ui.allStatuses')}</option>{(Object.keys(ACTIVITY_CHIP) as Activity[]).map(a=><option key={a} value={a}>{ACTIVITY_CHIP[a].label}</option>)}</select>
      </div>
      {list.failed&&<LoadFailed onRetry={list.retry}>{tr('ui.patientsCouldNotBeLoaded')}</LoadFailed>}
      <div className="afya-table-wrap">
        <table className="admin-table">
          <thead><tr><th>{tr('ui.patient')}</th><th>{tr('ui.patientId')}</th><th>{tr('ui.ageGender')}</th><th>{tr('ui.consultations')}</th><th>{tr('ui.lastVisit')}</th><th>{tr('ui.status')}</th><th style={{textAlign:'right'}}>{tr('ui.actions')}</th></tr></thead>
          <tbody>{page.map(p=>{const age=ageFrom(p.dateOfBirth,now);const chip=ACTIVITY_CHIP[activityOf(p,now)];return <tr key={p.key} className="admin-clickable-row" onClick={()=>onOpen(p)}>
            <td><div style={{display:'flex',alignItems:'center',gap:10}}><span className="afya-avatar" aria-hidden>{initialsOf(p.name)}</span><span style={{fontWeight:700}}>{p.name}</span></div></td>
            <td><Chip tone="outlined">{p.id}</Chip></td>
            <td>{age??'—'} · {genderLabel(p.gender)}</td>
            <td>{p.consultationsCount??0}<div className="afya-stat-note">{p.videoVisits??0} video · {p.chatSessions??0} chat</div></td>
            <td style={{whiteSpace:'nowrap'}}>{eatDate(p.lastConsultAt)}</td>
            <td><Chip tone={chip.tone}>{chip.label}</Chip></td>
            <td style={{textAlign:'right'}}><button type="button" className="afya-icon-btn" aria-label={tr('tpl.viewRecordOf', { name: p.name })} onClick={e=>{e.stopPropagation();onOpen(p);}}><Eye size={17}/></button></td>
          </tr>;})}</tbody>
        </table>
        {totals&&!page.length&&<EmptyState title={totals.patients?tr('ui2.noPatientsMatchTheseFilters'):tr('ui2.noPatientsYet')}>{totals.patients?tr('ui2.tryAnotherSearchOrFilter'):tr('ui2.patientsAppearHereOnceTheyRegister')}</EmptyState>}
        {!totals&&!list.failed&&<EmptyState title={tr('ui.loading')}/>}
      </div>
      <Pagination offset={list.offset} pageSize={DIRECTORY_PAGE} total={totals?.matching??0} busy={list.busy} onChange={list.show}/>
    </section>
  </div>;
}
