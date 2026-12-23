import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {ProgrammeDashboard,kenyaToday,pct} from '../src/components/operations/ProgrammeDashboard';
import type {ProgrammeHistory,ProgrammeKpis} from '../src/lib/api';
import {programmeQueryString} from '../src/lib/api';
import {indicatorRows,peerReferralRows,programmeJson,programmeSheets} from '../src/lib/programmeExport';

const kpis:ProgrammeKpis={
  period:{kind:'days',days:30,from:'2026-11-04T00:00:00Z',to:'2026-12-04T00:00:00Z'},
  peer:{contacts:12,sessions_held:9,missed:3,attendance_percent:75,patients_reached:8,referrals:4,referrals_booked:3,referrals_held:2,referrals_held_percent:50,referrals_by_peer:[{peer_id:'p1',peer_name:'Grace Wanjiku',referrals:3,booked:2,held:2,held_percent:67},{peer_id:'p2',peer_name:'Neema Kamau',referrals:1,booked:1,held:0,held_percent:0}],retention_cohort:0,retention_returned:0,retention_percent:null},
  doctor:{booked:20,attended:15,missed:5,cancelled:2,attendance_percent:75,patients_reached:14,doctors_active:3,retention_cohort:10,retention_returned:6,retention_percent:60},
};
const {referrals_by_peer:_ignored,...monthPeer}=kpis.peer;
const history:ProgrammeHistory={first_activity:'2026-10-17T08:00:00Z',months:[
  {month:'2026-12',from:'2026-11-30T21:00:00Z',to:'2026-12-04T09:00:00Z',in_progress:true,peer:{...monthPeer,contacts:5},doctor:kpis.doctor},
  {month:'2026-11',from:'2026-10-31T21:00:00Z',to:'2026-11-30T21:00:00Z',in_progress:false,peer:{...monthPeer,contacts:7},doctor:kpis.doctor},
]};

function withFetch(run:(urls:string[])=>Promise<void>){
  return async()=>{
    const before={fetch:globalThis.fetch,window:globalThis.window};const urls:string[]=[];
    globalThis.window={addEventListener(){},removeEventListener(){}} as unknown as Window&typeof globalThis;
    globalThis.fetch=(async(url:RequestInfo|URL)=>{urls.push(String(url));
      const data=String(url).includes('/history')?history:kpis;
      return new Response(JSON.stringify({success:true,data}),{headers:{'Content-Type':'application/json'}});}) as typeof fetch;
    try{await run(urls);}finally{globalThis.fetch=before.fetch;globalThis.window=before.window;}
  };
}
const button=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').find(b=>b.children.join('')===label)!;

test('percentages show a dash, never 0 %, when there is nothing to divide',()=>{
  assert.equal(pct(null),'—');
  assert.equal(pct(undefined),'—');
  assert.equal(pct(0),'0%');
  assert.equal(pct(75),'75%');
});

test('period queries: last N days, all time, or a Kenya date range',()=>{
  assert.equal(programmeQueryString({days:30}),'days=30');
  assert.equal(programmeQueryString({all:true}),'period=all');
  assert.equal(programmeQueryString({from:'2026-01-01',to:'2026-12-04'}),'from=2026-01-01&to=2026-12-04');
  // 22:30 UTC is already the next day in Nairobi.
  assert.equal(kenyaToday(new Date('2026-12-04T22:30:00Z')),'2026-12-05');
});

test('the programme dashboard shows the GHI indicators, the monthly history and switches period',withFetch(async urls=>{
  let v!:ReactTestRenderer;
  try{
    await act(async()=>{v=create(<ProgrammeDashboard/>);});
    const text=JSON.stringify(v.toJSON());
    for(const shown of [
      'GHI Programme Dashboard',
      'Anonymised monitoring of peer contacts, referrals, appointment attendance, missed appointments and retention.',
      'Peer navigation','Doctor consultations',
      'Peer contacts','8 patients reached','Referrals to a doctor','2 held (50%) · 3 booked','Referrals by Peer Navigator','Grace Wanjiku','Neema Kamau','67%',
      'Appointment attendance','9 held of 12 due','Missed appointments',
      'No patients in the previous period',
      'Consultations booked','2 cancelled','3 doctors active','6 of 10 came back','60%',
      'Monthly history','2026-12','(so far)','2026-11',
      'Excel','CSV','JSON',
      'Patient figures are counts only: no patient name or identifier is used. Peer Navigators (staff) are named in the referral table.',
    ])assert.ok(text.includes(shown),shown);
    assert.ok(urls.some(u=>u.includes('/admin/programme-kpis?days=30')),urls.join());
    assert.ok(urls.some(u=>u.includes('/admin/programme-kpis/history')),urls.join());

    await act(async()=>{button(v,'7 days').props.onClick();});
    assert.ok(urls.some(u=>u.includes('/admin/programme-kpis?days=7')),urls.join());
    await act(async()=>{button(v,'All time').props.onClick();});
    assert.ok(urls.some(u=>u.includes('/admin/programme-kpis?period=all')),urls.join());

    // Custom: nothing is requested until a valid range is applied.
    const before=urls.length;
    await act(async()=>{button(v,'Custom').props.onClick();});
    assert.equal(urls.length,before);
    // AW-9: the previous period's numbers are not shown under "Custom".
    const pending=JSON.stringify(v.toJSON());
    assert.ok(!pending.includes('Excel')&&!pending.includes('8 patients reached')&&!pending.includes('6 of 10 came back'),'no stale figures before a range is applied');
    const [from,to]=v.root.findAllByType('input');
    assert.equal(button(v,'Apply').props.disabled,true);
    await act(async()=>{from.props.onChange({target:{value:'2026-11-01'}});});
    await act(async()=>{to.props.onChange({target:{value:'2026-11-30'}});});
    await act(async()=>{v.root.findByType('form').props.onSubmit({preventDefault(){}});});
    assert.ok(urls.some(u=>u.includes('/admin/programme-kpis?from=2026-11-01&to=2026-11-30')),urls.join());
  }finally{act(()=>v.unmount());}
}));

test('downloads hold the same counts: selected period, every month and the peer table',()=>{
  const rows=indicatorRows(kpis,'Last 30 days',history);
  assert.equal(rows.length,4,'header, selected period, two months');
  assert.equal(rows[0][0],'Period');
  assert.deepEqual(rows[1].slice(0,4),['Last 30 days','2026-11-04','2026-12-04',12]);
  assert.equal(rows[2][0],'2026-12 (so far)');
  assert.equal(rows[3][3],7);
  assert.deepEqual(peerReferralRows(kpis)[1],['Grace Wanjiku',3,2,2,67]);
  const sheets=programmeSheets(kpis,'Last 30 days',history);
  assert.deepEqual(sheets.map(s=>s.name),['Selected period','Monthly history','Referrals by Peer Navigator']);
  assert.equal(sheets[1].rows.length,3);
  const json=JSON.parse(programmeJson(kpis,'Last 30 days',history));
  assert.equal(json.selected_period.peer.contacts,12);
  assert.equal(json.monthly_history.length,2);
});
