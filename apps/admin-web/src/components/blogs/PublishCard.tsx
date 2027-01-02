// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr, type MessageKey } from '@/lib/i18n';
import {useState} from 'react';
import type {AdminArticle} from '../../lib/blogContent';
import {Card,Chip} from '../ui/afya';
import {STATUS_CHIP} from './statusChip';

/** Status and actions for an article, video or quiz: Save draft, Publish
 *  (saves first), and for published entries Unpublish / Archive. */
export function PublishCard({article,noun,busy,canSave,problems,onSave,onPublish,onSchedule,onAction}:{
  article:AdminArticle|null;noun:string;busy:boolean;canSave:boolean;problems:string[];
  onSave:()=>void;onPublish:()=>void;onSchedule?:(when:string)=>void;onAction:(action:'unpublish'|'archive')=>void;
}){
  const [later,setLater]=useState('');
  const status=article?STATUS_CHIP[article.status]:STATUS_CHIP.DRAFT;
  const archived=article?.status==='ARCHIVED';const live=article?.status==='PUBLISHED';
  // Quizzes have no publishing time (no onSchedule): there Publish means now.
  const waiting=article?.status==='SCHEDULED'&&Boolean(onSchedule);const kept=live||waiting;
  return <Card title={tr('ui.publish')}>
    <div className="afya-stack" style={{gap:12}}>
      <div style={{display:'flex',alignItems:'center',gap:8,flexWrap:'wrap'}}>
        <Chip tone={status.tone}>{status.label}</Chip>
        {article?.scheduled_for&&<span className="afya-stat-note">{new Date(article.scheduled_for).toLocaleString('en-KE',{timeZone:'Africa/Nairobi'})} EAT</span>}
      </div>
      {problems.length>0&&<ul className="cms-problems">{problems.map(p=><li key={p}>{p}</li>)}</ul>}
      {!archived&&<div style={{display:'flex',gap:10}}>
        {/* Saving a live or scheduled entry makes it a draft; Update saves and puts it back. */}
        {!kept&&<button type="button" className="afya-btn-outline-green" style={{flex:1}} disabled={busy||!canSave} onClick={onSave}>{tr('ui.saveDraft')}</button>}
        <button type="button" className="afya-btn-primary" style={{flex:1}} disabled={busy||problems.length>0||(kept&&!canSave)} onClick={onPublish}>{busy?tr('ui2.working'):kept?tr('ui2.update'):tr('ui2.publish')}</button>
      </div>}
      {live&&<span className="afya-stat-note">{tr('ui.liveInThePatientAppChanges')}</span>}
      {waiting&&<span className="afya-stat-note">{tr('ui.scheduledUpdateKeepsTheTime')}</span>}
      {!live&&!archived&&onSchedule&&<details className="cms-later">
        <summary>{waiting?tr('ui2.reschedule'):tr('ui.publishLater')}</summary>
        <label htmlFor="publish-later" className="afya-field-label">{tr('ui.dateAndTimeAfricaNairobi')}</label>
        <div style={{display:'flex',gap:8,flexWrap:'wrap'}}>
          <input id="publish-later" className="afya-input" type="datetime-local" value={later} onChange={e=>setLater(e.target.value)} style={{flex:'1 1 170px',minWidth:0}}/>
          <button type="button" className="afya-btn-secondary" disabled={busy||!later||problems.length>0} onClick={()=>onSchedule(later)}>{tr('ui.schedule')}</button>
        </div>
      </details>}
      {article&&!archived&&<div style={{display:'flex',gap:8,flexWrap:'wrap',borderTop:'1px solid var(--afya-line-soft)',paddingTop:12}}>
        {(live||article.status==='SCHEDULED')&&<button type="button" className="afya-btn-secondary" disabled={busy} onClick={()=>onAction('unpublish')}>{tr('ui.unpublish')}</button>}
        <button type="button" className="afya-btn-danger" disabled={busy} onClick={()=>{if(window.confirm(tr(`tpl.${noun}.archive` as MessageKey)+(canSave?'\n\n'+tr('ui2.archiveLosesChanges'):'')))onAction('archive');}}>{tr('ui.archive')}</button>
      </div>}
      {archived&&<span className="afya-stat-note">{tr('ui.archivedItIsNoLongerShown')}</span>}
      <span className="afya-stat-note">{tr('ui.publishingSendsNoNotificationToPatients')}</span>
    </div>
  </Card>;
}
