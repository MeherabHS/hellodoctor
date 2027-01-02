import test from 'node:test';
import assert from 'node:assert/strict';
import {setCurrentLocale as setLocaleForTests,tr} from '../src/lib/i18n/core';
import {openingHoursErrors,publishProblems,statusLabel,weekdayLabels} from '../src/lib/facilityContent';
import {eatDate} from '../src/components/ui/afya';

// AW-22 (bug audit 2026-12-22): these stayed English in Kiswahili mode.
test('facility checks, labels and dates follow the language; English is unchanged',()=>{
  const reversed={MON:{periods:[{open:'17:00',close:'08:00'}]}};
  const overlap={MON:{periods:[{open:'08:00',close:'12:00'},{open:'11:00',close:'14:00'}]}};
  setLocaleForTests('en');
  assert.deepEqual(openingHoursErrors(reversed),['Monday: closing time must be after opening time (tick "closes next day" if it closes after midnight).']);
  assert.deepEqual(openingHoursErrors(overlap),['Monday: opening periods overlap.']);
  assert.equal(statusLabel.DRAFT,'Draft');
  assert.equal(eatDate('2026-11-13T08:00:00Z'),'Nov 13, 2026');
  setLocaleForTests('sw');
  try{
    assert.equal(weekdayLabels.MON,'Jumatatu');
    assert.deepEqual(openingHoursErrors(overlap),['Jumatatu: vipindi vya kufunguliwa vinaingiliana.'],'one overlap message, not two');
    assert.ok(publishProblems({county:'',location_text:'',contact_phone:'',google_maps_url:'',services:[]} as never,false).includes('Picha ya kituo inahitajika.'));
    assert.equal(statusLabel.PUBLISHED,tr('ui.published'));
    assert.ok(!eatDate('2026-11-13T08:00:00Z').startsWith('Nov'),'Kiswahili date');
  }finally{setLocaleForTests('en');}
});

test('the Incidents page and its labels are in Kiswahili in Kiswahili mode',async()=>{
  const React=await import('react');
  const {act,create}=await import('react-test-renderer');
  const {IncidentsPage}=await import('../src/components/operations/IncidentsPage');
  const previous=globalThis.fetch;let item:unknown;globalThis.fetch=async url=>new Response(JSON.stringify({success:true,data:String(url).includes('system-errors')?{total:1,items:[item]}:null}));
  setLocaleForTests('sw');
  try{
    item={id:'a',trace_id:'T-a',logged_at:'2026-12-01T08:00:00Z',last_seen_at:'2026-12-01T08:00:00Z',occurrence_count:3,severity:'CRITICAL',subsystem:'DATABASE',component:'db',action_attempted:'q',error_code:'E1',error_message:'boom',status:'OPEN',impacted_user_id:null,client_context:{client:'PATIENT_FLUTTER',error_type:'x',screen:'Home',operation:'load',app_version:'1',build_number:'1',platform:'android'}};
    const noop=()=>{};let v:import('react-test-renderer').ReactTestRenderer|undefined;
    await act(async()=>{v=create(React.createElement(IncidentsPage,{round:0,summary:{total:1,open:1,acknowledged:0,resolved:0,ignored:0,unresolved:1,actionable_unresolved:1,critical_unresolved:1,severity_critical:1,severity_error:0,severity_warning:0,severity_info:0},search:'',setSearch:noop,severity:'ALL',setSeverity:noop,subsystem:'ALL',setSubsystem:noop,status:'ALL',setStatus:noop,busyId:null,onInspect:noop,onResolve:noop,onExport:noop,onRefresh:async()=>{}}));});
    const text=JSON.stringify(v!.toJSON());v!.unmount();
    for(const shown of ['Hitilafu za Programu na Matukio','Matukio yaliyo wazi','Sehemu zote','Hifadhidata','Hatari','Hayajatatuliwa','mara 3','Mgonjwa'])assert.ok(text.includes(shown),shown);
    for(const english of ['Open incidents','All modules','Database','Critical','Unresolved','occurrences','Total logged'])assert.ok(!text.includes(english),english);
  }finally{setLocaleForTests('en');globalThis.fetch=previous;}
});
