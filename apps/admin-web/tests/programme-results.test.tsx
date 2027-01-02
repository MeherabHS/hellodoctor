import React from 'react';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {ResultsDashboard,kenyaToday,waiting} from '../src/components/operations/ResultsDashboard';
import {Waiting} from '../src/components/ui/afya';
import {ProgrammePeers} from '../src/components/operations/ProgrammePeers';
import {indicatorRows,peerRows,percent,programmeFile,programmeSheets,rightNowRows,success} from '../src/lib/programmeExport';
import {buildProgrammePdf} from '../src/lib/programmePdf';
import {allText,readPdf} from './pdf-reader';
import {clearAdminRuntime,decideAdminPeer,type AdminOverview,type CommandTelemetry} from '../src/lib/api';
import {setCurrentLocale} from '../src/lib/i18n/core';
import {typingPause} from './directory-server';
import {counted,months,results} from './results-fixture';

const words=(n:ReactTestInstance|string):string=>typeof n==='string'?n:n.children.map(words).join('');
const button=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').find(b=>words(b).includes(label))!;
const press=(b:ReactTestInstance)=>act(async()=>{b.props.onClick();});
const people=results.peers!.top;
const totals={...results.peers!.others,peers:150,matching:150,referrals:43,held:20,open:2,not:21};

const sent:unknown[]=[];
function serve(t:TestContext,answer:(path:string)=>unknown=path=>path.includes('report-exports')?{recorded:true}:path.includes('programme-months')?months:path.includes('programme-peers')?{counted_at:results.counted_at,totals,people}:results){
  clearAdminRuntime();sent.length=0;const asked:string[]=[];
  t.mock.method(globalThis,'fetch',async(url:string,init?:RequestInit)=>{
    const path=String(url).replace('/api/proxy/admin/','');asked.push(path);
    if(init?.method==='POST')sent.push(JSON.parse(String(init.body)));
    const data=answer(path);
    return data instanceof Response?data:new Response(JSON.stringify({success:true,data}));
  });
  return asked;
}
async function show(t:TestContext,page:React.ReactElement){
  let v!:ReactTestRenderer;await act(async()=>{v=create(page);});
  t.after(()=>act(()=>v.unmount()));return v;
}

test('the first screen: every total is the sum of the parts beside it, compared with the period before',async t=>{
  const asked=serve(t);const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);const text=words(v.root);
  for(const shown of ['Programme results','The last 30 days, compared with the 30 days before. Counted at 08:58, the same for every Admin.',
    'People reached172','▲ 22 more (150 before)','84 by a doctor + 106 by a peer − 18 by both',
    'New patients41','No change (41 before)',
    'Visits held247','▼ 3 less (250 before)','247 held + 30 missed = 277 due. Attendance 89%',
    '20 of 43','20 visits held + 2 booked + 21 no visit yet = 43','9 of those without a visit were referred less than 30 days ago.',
    '60 35%','60 came back + 112 first time = 172 people',
    '1 day 18 h','▼ 8 h less (2 days 2 h before)','Doctor 2 days 1 h, peer 3 h',
  ])assert.ok(text.includes(shown),shown);
  assert.deepEqual(asked,['programme-results?days=30'],'one request, and nothing for the files');
  const rows=v.root.findByProps({'aria-label':'Every visit, counted once'}).findAllByType('tr').map(words);
  assert.deepEqual(rows,['ServiceHeldGoing on nowCancelledNot accepted by the peerMissedTotal','Doctor159224026211','Peer Navigator880534100','Together247229330311']);
  // Less waiting is better, fewer visits are not.
  assert.deepEqual(v.root.findAllByProps({className:'better'}).map(words),['▲ 22 more','▼ 8 h less']);
  assert.deepEqual(v.root.findAllByProps({className:'worse'}).map(words),['▼ 3 less']);
});

test('small groups are never shown alone, and too few visits get no percentage',async t=>{
  serve(t);const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);const text=words(v.root);
  assert.ok(text.includes('18–19small group, not shownsmall group, not shown'));
  assert.ok(text.includes('Groups with fewer than 11 people are not shown alone, so nobody can be recognised: 19 people together.'));
  const counties=v.root.findByProps({'aria-label':'By county'}).findAllByType('tr').map(words);
  assert.deepEqual(counties.slice(1),['Kisumu100201402088%','Nairobi70211041091%','Not chosen yetAccounts from before the question2030—','Together172412473089%']);
  const peers=v.root.findByProps({'aria-label':'Referrals by Peer Navigator'}).findAllByType('tr').map(words);
  assert.deepEqual(peers.slice(1),['Grace Wanjiku8131267%','Brian Otieno3036—','148 other peers91152536%','Together202214347%']);
  assert.equal(success({held:1,referrals:1}),null);assert.equal(percent(null),'—');assert.equal(percent(0),'0%');
  assert.deepEqual([waiting(null),waiting(0.4),waiting(24),waiting(23.6)],['—','0 h','1 day','1 day']);
});

test('a county and a period ask the server once each; a range waits for Apply',async t=>{
  const asked=serve(t);const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);
  const choose=async(label:string)=>{await press(button(v,label));await act(typingPause);};
  await choose('Nairobi');await choose('All time');
  assert.deepEqual(asked.slice(1),['programme-results?days=30&county=Nairobi','programme-results?period=all&county=Nairobi']);
  assert.equal(v.root.findAllByProps({'aria-label':'By county'}).length,0);
  await choose('Custom');
  assert.equal(asked.length,3);assert.ok(!words(v.root).includes('Counting'),'nothing is asked before Apply');assert.ok(!words(v.root).includes('People reached'),'no older figures under another label');
  const [from,to]=v.root.findAllByType('input');assert.equal(button(v,'Apply').props.disabled,true);
  await act(async()=>{from.props.onChange({target:{value:'2026-11-01'}});});await act(async()=>{to.props.onChange({target:{value:'2026-11-30'}});});
  await act(async()=>{v.root.findByType('form').props.onSubmit({preventDefault(){}});});await act(typingPause);
  assert.equal(asked[3],'programme-results?from=2026-11-01&to=2026-11-30&county=Nairobi');
  // 22:30 in UTC is already the next day in Nairobi.
  assert.equal(kenyaToday(new Date('2026-12-04T22:30:00Z')),'2026-12-05');
});

test('a county or a period seen a moment ago is shown at once, without a question',async t=>{
  // 23:40 in Nairobi.
  t.mock.timers.enable({apis:['Date'],now:Date.parse('2027-01-02T20:40:00Z')});const clock=(at:string)=>t.mock.timers.setTime(Date.parse(at));
  const where=(path:string)=>path.includes('county=Kisumu')?7:path.includes('county=Nairobi')?8:path.includes('days=7')?9:172;
  const asked=serve(t,path=>({...results,now:{...results.now,reached:where(path)}}));
  const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);
  const reached=()=>/People reached(\d+?)(?=▲|▼|No change)/.exec(words(v.root))?.[1];
  const look=async(label:string)=>{await press(button(v,label));await act(typingPause);};
  for(const label of ['Kisumu','Nairobi','Both counties','7 days','30 days'])await look(label);
  assert.equal(asked.length,4,'both counties and 30 days were on the screen at the start');
  // Once more, and quickly: no spinner, no request, each time its own figures.
  for(let round=0;round<3;round++)for(const [label,people] of [['Kisumu','7'],['Nairobi','8'],['Both counties','172'],['7 days','9'],['30 days','172']]){
    await press(button(v,label));assert.equal(reached(),people,label);assert.equal(v.root.findAllByProps({className:'afya-spinner'}).length,0);
  }
  await act(typingPause);assert.equal(asked.length,4);
  // The page was left and opened again.
  const again=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);assert.ok(words(again.root).includes('People reached172'));assert.equal(asked.length,4);
  // Five minutes later, or after a change by this Admin, the server is asked.
  clock('2027-01-02T20:45:00Z');await look('Kisumu');assert.equal(asked.length,5);await look('30 days');assert.equal(asked.length,5);
  await decideAdminPeer('p1','suspend');const n=asked.length;await look('Nairobi');assert.equal(asked.length,n+1);
  // Somebody else signs in here.
  clearAdminRuntime();await look('Nairobi');assert.equal(asked.length,n+1);await look('Kisumu');assert.equal(asked.length,n+2);
  // Two minutes later a new day begins in Kenya: the last 30 days are other days.
  clock('2027-01-02T20:58:00Z');await look('Nairobi');assert.equal(asked.length,n+3);
  clock('2027-01-02T20:59:59Z');await look('Kisumu');await look('Nairobi');assert.equal(asked.length,n+4);
  clock('2027-01-02T21:00:00Z');await look('Kisumu');assert.equal(asked.length,n+5);assert.match(asked.at(-1)!,/county=Kisumu/);
});

test('Refresh asks the server and keeps the figures on the screen meanwhile, also when it fails',async t=>{
  let reached=172,down=false;const asked=serve(t,()=>down?new Response('{}',{status:500}):{...results,now:{...results.now,reached}});
  const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);assert.equal(asked.length,1);
  reached=180;await act(async()=>{button(v,'Refresh').props.onClick();});
  assert.deepEqual(asked,['programme-results?days=30','programme-results?days=30']);assert.ok(words(v.root).includes('People reached180'));
  await act(()=>new Promise(r=>setTimeout(r,800)));
  down=true;await act(async()=>{button(v,'Refresh').props.onClick();});await act(()=>new Promise(r=>setTimeout(r,800)));
  assert.ok(words(v.root).includes('The results could not be loaded.')&&words(v.root).includes('People reached180'));
});

test('while the server counts the page says so, and only the last period chosen is asked for',async t=>{
  let busy=true;const asked=serve(t,path=>busy&&path.includes('days=90')?new Response('{}',{status:408}):results);
  const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);
  const spins=()=>v.root.findAllByProps({className:'afya-spinner'}).length;
  assert.equal(spins(),0);
  await press(button(v,'7 days'));await press(button(v,'All time'));await press(button(v,'90 days'));
  assert.equal(spins(),1);assert.ok(words(v.root).includes('Counting the results…'));assert.ok(!words(v.root).includes('People reached'));
  await act(typingPause);
  assert.deepEqual(asked.slice(1),['programme-results?days=90'],'one request for three clicks');
  // Later than the service lets anybody wait: it is asked for again, more often than other reads.
  for(let i=0;i<30&&asked.length<5;i++)await act(()=>new Promise(r=>setTimeout(r,250)));
  assert.ok(asked.length>=5&&spins()===1);assert.ok(!words(v.root).includes('could not be loaded'));
  // Another period is chosen: nobody asks for the old one any more.
  await press(button(v,'7 days'));await act(typingPause);
  for(let i=0;i<40&&spins();i++)await act(()=>new Promise(r=>setTimeout(r,50)));
  assert.equal(spins(),0);assert.ok(words(v.root).includes('People reached172'));
  const old=asked.filter(a=>a.includes('days=90')).length;busy=false;
  await act(()=>new Promise(r=>setTimeout(r,2100)));
  assert.equal(asked.filter(a=>a.includes('days=90')).length,old);
});

test('a long count says why it takes time',async t=>{
  t.mock.timers.enable({apis:['setTimeout']});
  const v=await show(t,<Waiting title="Counting" longer="Still counting"/>);
  assert.equal(words(v.root),'Counting');
  await act(async()=>{t.mock.timers.tick(5000);});
  assert.equal(words(v.root),'CountingStill counting');
});

test('a failed count says so and can be tried again',async t=>{
  let down=true;serve(t,()=>down?new Response('{}',{status:503}):results);
  const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);
  for(let i=0;i<40&&!words(v.root).includes('could not');i++)await act(()=>new Promise(r=>setTimeout(r,250)));
  assert.ok(words(v.root).includes('The results could not be loaded.'));assert.ok(!words(v.root).includes('People reached'));
  down=false;await press(button(v,'Try again'));
  for(let i=0;i<40&&!words(v.root).includes('reached');i++)await act(()=>new Promise(r=>setTimeout(r,50)));
  assert.ok(words(v.root).includes('People reached172'));
});

test('a Content Admin sees the numbers at the top only',async t=>{
  const asked=serve(t,()=>counted);const v=await show(t,<ResultsDashboard cardsOnly/>);const text=words(v.root);
  assert.ok(text.includes('People reached172')&&text.includes('Waiting time'));
  for(const gone of ['Custom','Peer Navigator','month by month','Who was reached','By county','Export'])assert.ok(!text.includes(gone),gone);
  assert.deepEqual(asked,['programme-results?days=30']);
});

test('the page speaks Kiswahili too',async t=>{
  setCurrentLocale('sw');t.after(()=>setCurrentLocale('en'));
  serve(t);const text=words((await show(t,<ResultsDashboard onAllPeers={()=>{}}/>)).root);
  for(const shown of ['Matokeo ya programu','Watu waliofikiwa','Siku 1 saa 18','kundi dogo, halionyeshwi','Waelekezi rika wengine 148'])assert.ok(text.includes(shown),shown);
  for(const english of ['People','Visits','before','Together','Missed','results.'])assert.ok(!text.includes(english),english);
});

test('all Peer Navigators: one page at a time, searched and sorted by the server',async t=>{
  const asked=serve(t);let back=0;
  const v=await show(t,<ProgrammePeers query={{days:30,county:'Kisumu'}} label="The last 30 days" onBack={()=>{back++;}}/>);
  const first='programme-peers?days=30&county=Kisumu&sort=referrals&limit=20';
  assert.deepEqual(asked.map(a=>a.replace(/&(q|works_in)=(?=&|$)/g,'').replace('&offset=0','')),[first]);
  assert.ok(words(v.root).includes('All Peer Navigators (150)')&&words(v.root).includes('Together202214347%'));
  // Three letters, one request.
  const field=()=>v.root.findByProps({'aria-label':'Search Peer Navigators'});
  for(const value of ['g','gr','gra'])await act(async()=>{field().props.onChange({target:{value}});});
  await act(typingPause);
  assert.equal(asked.length,2);assert.match(asked[1],/[?&]q=gra&/);
  await act(async()=>{v.root.findByProps({'aria-label':'Order'}).props.onChange({target:{value:'fewest'}});});await act(typingPause);
  assert.match(asked[2],/sort=fewest/);
  await press(button(v,'Back to the dashboard'));assert.equal(back,1);
});

test('the PDF holds every number of the other files, its tables add up, and the page makes it',async t=>{
  const overview={total_doctors:160,on_duty_doctors:61,pending_professional_verification:2,pending_peers:32,pending_grievances:4,oldest_approval_hours:217,oldest_complaint_hours:75} as AdminOverview;
  const report={label:'Both counties, the last 30 days',results,months,peers:people,rightNow:rightNowRows(overview,{active_sessions_count:2,peer_ongoing_count:1} as CommandTelemetry)};
  const by='Wanjiru Otieno (admin@example.test)';const pdf=readPdf(buildProgrammePdf(report,{at:new Date('2027-01-02T06:00:00Z'),by}));const text=allText(pdf);
  // Every page says who downloaded it and when; the months are plain numbers, not bars.
  for(const p of pdf.pages)for(const said of [`Downloaded by ${by}`,'Made on 2 January 2027 at 09:00, Kenya time'])assert.ok(p.some(x=>x.text===said),said);
  assert.ok(!text.includes('as a bar'));
  for(const shown of ['Programme results','Both counties, the last 30 days. Counted on 2 January 2027','22 more (150 before)','20 of 43 (47%)','1 day 18 h','8 h less (2 days 2 h before)','small group, not shown','2026-11'])assert.ok(text.includes(shown),shown);
  // Every cell of every sheet is printed; long ones may be wrapped.
  const printed=text.replace(/\s/g,'');
  for(const sheet of programmeSheets(report)){assert.ok(text.includes(sheet.name),sheet.name);
    for(const cell of sheet.rows.flat())if(cell!=null)assert.ok(printed.includes((typeof cell==='number'?cell.toLocaleString('en-KE'):String(cell)).replace(/\s/g,'')),`${sheet.name}: ${cell}`);}
  const lines=pdf.pages.flatMap(p=>[...new Set(p.map(x=>x.y))].map(y=>p.filter(x=>x.y===y).map(x=>x.text).join('|')));
  for(const sum of ['Together|247|2|29|3|30|311','Together|172|41|247|30|89'])assert.ok(lines.includes(sum),sum);
  for(const p of pdf.pages)for(const x of p)assert.ok(x.x>=29&&x.y>=15&&x.y<=575,x.text);
  // A short table is never cut, a full stop never doubled, and peers without a referral share one line.
  for(const head of ['How it is counted','What it means','Total','County of the patient','Women','Month','County'])assert.equal(pdf.pages.filter(p=>p.some(x=>x.text===head)).length,1,head);
  assert.ok(pdf.pages[0].some(x=>x.text==='Doctors on duty'));assert.ok(!text.includes('…'));
  assert.deepEqual(pdf.pages.map((p,i)=>p.some(x=>x.text==='This period')?i+1:0).filter(Boolean),[2]);
  const idle=allText(readPdf(buildProgrammePdf({...report,label:'The last 30 days.',peers:[...people,...[1,2,3].map(i=>({...people[0],id:`q${i}`,peer_name:`Idle ${i}`,referrals:0,held:0,open:0,not:0}))]},{at:new Date()})));
  assert.ok(idle.includes('3 others made no referral')&&!idle.includes('Idle')&&!idle.includes('..'));
  // 500 peers: the head is on every page, and nobody is lost.
  const many=readPdf(buildProgrammePdf({...report,peers:Array.from({length:500},(_,i)=>({...people[0],id:`p${i}`,peer_name:`Peer number ${i}`}))},{at:new Date()}));
  assert.equal(allText(many).match(/Peer number/g)!.length,500);
  assert.ok(many.pages.slice(-5).every(p=>p.some(x=>x.text==='Visit booked')));
  // The button reads the months and the names once, like the other files.
  const asked=serve(t);const saved:string[]=[];
  t.mock.method(URL,'createObjectURL',()=>'blob:x');t.mock.method(URL,'revokeObjectURL',()=>{});
  const link={click(){saved.push(link.download);},download:'',href:'',remove(){},style:{}};
  const old=globalThis.document;Object.assign(globalThis,{document:{createElement:()=>link,body:{appendChild(){},append(){}}}});t.after(()=>{Object.assign(globalThis,{document:old});});
  const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);
  const save=async(kind:string,files:number)=>{await press(button(v,'Export'));await press(button(v,kind));for(let i=0;i<20&&saved.length<files;i++)await act(()=>new Promise(r=>setTimeout(r,20)));};
  assert.equal(button(v,'PDF'),undefined,'the list opens with the button');
  await save('PDF',1);
  assert.match(saved[0],/^programme-results-\d{4}-\d\d-\d\d\.pdf$/);assert.equal(asked.length,4);assert.equal(button(v,'PDF'),undefined,'and closes with a choice');
  // The Activity Log is told first: what, which kind, which days and county.
  assert.match(asked[3],/report-exports$/);assert.deepEqual(sent,[{report:'PROGRAMME_RESULTS',kind:'PDF',days:30}]);
  await press(button(v,'Nairobi'));await act(typingPause);await save('Excel',2);
  assert.deepEqual(sent[1],{report:'PROGRAMME_RESULTS',kind:'XLSX',days:30,county:'Nairobi'});
});

test('the files hold the same numbers, every month, every peer and how each number is counted',()=>{
  const report={label:'The last 30 days',results,months,peers:people};
  const rows=indicatorRows(report);
  assert.deepEqual(rows[0],['Indicator','The last 30 days','Period before','How it is counted']);
  assert.deepEqual(rows[1].slice(0,3),['People reached',172,150]);
  assert.ok(rows.every(r=>r.length===4&&String(r[3]).length>10));
  assert.deepEqual(programmeSheets(report).map(s=>s.name),['Results','Visits','By county','Age and sex','By month','Referrals by peer']);
  assert.deepEqual(peerRows(people)[2],['Brian Otieno','Nairobi',3,0,3,6,null]);
  const [name,csv]=programmeFile('csv',report,new Date('2026-12-26T22:00:00Z'));
  assert.equal(name,'programme-results-2026-12-27.csv');
  for(const line of ['2027-01 (so far),12,14,3','2026-11,90,120,77','18-19,"small group, not shown","small group, not shown"','Not chosen yet,2,0,3,0,'])assert.ok(String(csv).includes(line),line);
  const json=JSON.parse(String(programmeFile('json',report)[1]));
  assert.equal(json.now.reached,172);assert.equal(json.months.length,3);assert.equal(json.peers.length,2);
  const [excel,bytes]=programmeFile('xlsx',report);assert.ok(excel.endsWith('.xlsx')&&bytes instanceof Uint8Array);
});

test('no file is made when the Activity Log could not be told',async t=>{
  serve(t,path=>path.includes('report-exports')?{recorded:false}:path.includes('programme-months')?months:path.includes('programme-peers')?{counted_at:results.counted_at,totals,people}:results);
  let files=0;t.mock.method(URL,'createObjectURL',()=>{files++;return 'blob:x';});
  const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);
  await press(button(v,'Export'));await press(button(v,'CSV'));
  for(let i=0;i<40&&!words(v.root).includes('could not be made');i++)await act(()=>new Promise(r=>setTimeout(r,25)));
  assert.ok(words(v.root).includes('The file could not be made. Please try again.'));assert.equal(files,0);
});

test('the export button and all choices are at the top, and the list closes with Escape or a click elsewhere',async t=>{
  serve(t);const v=await show(t,<ResultsDashboard onAllPeers={()=>{}}/>);
  const bar=v.root.findByProps({className:'res-bar'});
  for(const label of ['Export','Both counties','Kisumu','Nairobi','7 days','30 days','90 days','All time','Custom'])assert.ok(bar.findAllByType('button').some(b=>words(b).includes(label)),label);
  assert.deepEqual(bar.findAllByProps({'aria-pressed':true}).map(words),['Both counties','30 days']);
  const menu=()=>v.root.findByProps({className:'afya-menu'});const open=()=>menu().findAllByType('button').length>1;
  for(const close of [()=>menu().props.onKeyDown({key:'Escape'}),()=>menu().props.onBlur({currentTarget:{contains:()=>false},relatedTarget:null})]){
    await press(button(v,'Export'));assert.ok(open());await act(async()=>{close();});assert.ok(!open());
  }
});
