// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useState} from 'react';
import {tr,type MessageKey} from '@/lib/i18n';
import {ArrowLeft} from 'lucide-react';
import {getProgrammePeers,recordReportExport,type PeerSort,type ResultsQuery} from '../../lib/api';
import {peerRows,percent,success} from '../../lib/programmeExport';
import {buildXlsx,downloadFile,toCsv} from '../../lib/xlsx';
import {DIRECTORY_PAGE,useDirectory} from '../../lib/useDirectory';
import {EmptyState,PageHead,Pagination,SearchField} from '../ui/afya';

const SORTS:[PeerSort,MessageKey][]=[['referrals','results.sortReferrals'],['held','results.sortHeld'],['not','results.sortNot'],['fewest','results.sortFewest'],['name','results.sortName']];
const HEAD:MessageKey[]=['results.peer','results.county','results.colHeld','results.colBooked','results.colNot','results.colReferrals','results.colSuccess'];

/**
 * Every Peer Navigator (product owner, 2027-01-02) with their referrals. The
 * server searches, sorts and cuts the page, so 150 or 1,500 peers cost this
 * page the same. A file with everybody is only made when it is asked for.
 */
export function ProgrammePeers({query,label,onBack}:{query:ResultsQuery;label:string;onBack:()=>void}){
  const [search,setSearch]=useState('');
  const [works,setWorks]=useState('');
  const [sort,setSort]=useState<PeerSort>('referrals');
  const [making,setMaking]=useState(false);
  const [noFile,setNoFile]=useState(false);
  const asked={...query,q:search.trim(),works_in:works,sort};
  const list=useDirectory(getProgrammePeers,asked);
  const t=list.totals;

  async function file(kind:'xlsx'|'csv'){
    setMaking(true);setNoFile(false);
    try{
      const {people}=await getProgrammePeers({...asked,limit:5000,offset:0});
      await recordReportExport('REFERRALS_BY_PEER',kind,{...query,rows:people.length});
      const rows=peerRows(people);
      if(kind==='csv')downloadFile('referrals-by-peer.csv',toCsv(rows),'text/csv;charset=utf-8');
      else downloadFile('referrals-by-peer.xlsx',buildXlsx([{name:'Referrals by peer',rows}]),'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    }catch{setNoFile(true);}finally{setMaking(false);}
  }

  const rateOf=(sums:{held:number;referrals:number})=>{const rate=success(sums);return <td className="num" title={rate==null?tr('results.tooFew',{few:10}):undefined}>{percent(rate)}</td>;};
  return <div className="afya-stack">
    <div><button type="button" className="afya-btn-secondary" onClick={onBack}><ArrowLeft size={16} aria-hidden/> {tr('results.back')}</button></div>
    <PageHead title={tr('results.allPeersTitle',{n:t?.peers??'—'})} subtitle={label} actions={<span style={{display:'inline-flex',gap:8}}>
      {(['xlsx','csv'] as const).map(kind=><button key={kind} type="button" className="afya-btn-secondary" disabled={making||!t?.matching} onClick={()=>void file(kind)}>{kind==='xlsx'?'Excel':'CSV'}</button>)}</span>}/>
    {noFile&&<div className="afya-login-error" role="alert">{tr('results.fileFailed')}</div>}
    <section className="admin-card">
      <div className="afya-filter-bar">
        <SearchField label={tr('results.search')} placeholder={tr('results.searchHint')} maxLength={80} value={search} onChange={setSearch}/>
        <select className="afya-select" aria-label={tr('results.worksIn')} value={works} onChange={e=>setWorks(e.target.value)}><option value="">{tr('results.worksBoth')}</option><option>Kisumu</option><option>Nairobi</option></select>
        <select className="afya-select" aria-label={tr('results.order')} value={sort} onChange={e=>setSort(e.target.value as PeerSort)}>{SORTS.map(([id,text])=><option key={id} value={id}>{tr(text)}</option>)}</select>
      </div>
      {list.failed&&<div className="afya-login-error" role="alert" style={{marginBottom:12}}>{tr('results.listFailed')} <button type="button" className="afya-btn-secondary" onClick={list.retry}>{tr('results.tryAgain')}</button></div>}
      <div className="afya-table-wrap"><table className="admin-table res-table" aria-label={tr('results.byPeerTitle')} aria-busy={list.busy}>
        <thead><tr>{HEAD.map((h,i)=><th key={h} className={i>1?'num':undefined}>{tr(h)}</th>)}</tr></thead>
        <tbody>{list.people.map(p=><tr key={p.id}><td style={{fontWeight:700}}>{p.peer_name}</td><td>{p.county}</td><td className="num">{p.held}</td><td className="num">{p.open}</td><td className="num">{p.not}</td><td className="num res-total">{p.referrals}</td>{rateOf(p)}</tr>)}
          {t&&t.matching>0&&<tr className="res-sum"><td style={{fontWeight:700}}>{t.matching===t.peers?tr('results.together'):tr('results.these',{n:t.matching})}</td><td/><td className="num">{t.held}</td><td className="num">{t.open}</td><td className="num">{t.not}</td><td className="num res-total">{t.referrals}</td>{rateOf(t)}</tr>}
        </tbody>
      </table>
      {t&&!t.matching&&<EmptyState title={tr('results.nobody')}>{tr('results.nobodyHint')}</EmptyState>}</div>
      <Pagination offset={list.offset} pageSize={DIRECTORY_PAGE} total={t?.matching??0} busy={list.busy} onChange={list.show}/>
    </section>
  </div>;
}
