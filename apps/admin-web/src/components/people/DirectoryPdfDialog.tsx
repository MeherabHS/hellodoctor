// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useRef,useState} from 'react';
import {tr,type MessageKey} from '@/lib/i18n';
import {recordDirectoryExport,type FileAsked} from '../../lib/api';
import {FILE_PEOPLE,LETTERS,fileParts,fileText,namesText,peopleText,peopleUnder,type LetterCounts,type Names} from '../../lib/directoryFile';
import {buildDirectoryPdf,directoryFileName,usedFilters,type DirectoryReport,type ReportFilter} from '../../lib/directoryPdf';
import type {PdfImage} from '../../lib/pdf';
import {downloadFile} from '../../lib/xlsx';
import {ExportPasswordDialog} from './ExportPasswordDialog';

/** What a directory gives its PDF; the search and the filters are the page's own. */
export interface DirectoryPdf {
  title: string;
  filters: readonly ReportFilter[];
  /** The page's own order, when it is not by name. */
  newest?: MessageKey;
  /** Counts the people of the list by letter. */
  letters: () => Promise<LetterCounts>;
  /** Reads the chosen people, in one request. */
  report: (asked: FileAsked, filters: readonly ReportFilter[]) => Promise<DirectoryReport>;
}

/** The app's logo as a JPEG on white, or null when the browser cannot make one (the name is printed either way). */
async function loadLogo():Promise<PdfImage|null>{
  try{
    const image=new Image();image.src='/brand/afya_logo.png';
    await Promise.race([image.decode(),new Promise((_,reject)=>setTimeout(()=>reject(new Error('logo')),3000))]);
    const size=192;const canvas=document.createElement('canvas');canvas.width=size;canvas.height=size;
    const paint=canvas.getContext('2d')!;
    paint.fillStyle='#fff';paint.fillRect(0,0,size,size);paint.drawImage(image,0,0,size,size);
    const blob=await new Promise<Blob|null>(resolve=>canvas.toBlob(resolve,'image/jpeg',0.92));
    return blob?.type==='image/jpeg'?{jpeg:new Uint8Array(await blob.arrayBuffer()),width:size,height:size}:null;
  }catch{return null;}
}

/**
 * Who goes into the PDF, in which order, and the password (product owner,
 * 2026-12-28). The letters were counted once when the window opened; the
 * chosen people are read once, when "Download PDF" is pressed, and the
 * download is on record before the file is made.
 */
export function DirectoryPdfDialog({pdf,counts,madeBy,onClose}:{pdf:DirectoryPdf;counts:LetterCounts;madeBy?:string|null;onClose:()=>void}){
  const all=peopleUnder(counts);const tooLong=all>FILE_PEOPLE;
  const [who,setWho]=useState<'all'|'some'|null>(tooLong?null:'all');
  const [chosen,setChosen]=useState<Names>(['A','Z']);const [byName,setByName]=useState(true);
  const names=who==='some'?chosen:null;
  const people=who?peopleUnder(counts,names??undefined):0;
  const choose=(next:Names)=>{setWho('some');setChosen(next);};
  const order=tr(byName?'directoryPdf.aToZ':pdf.newest!);

  // Kept for a second try with the right password.
  const read=useRef<{asked:string;report:DirectoryReport}|null>(null);
  async function prepare(){
    const asked:FileAsked={...(names&&{names_from:names[0],names_to:names[1]}),...(byName&&{order:'name'})};
    const key=JSON.stringify(asked);
    if(read.current?.asked!==key)read.current={asked:key,report:await pdf.report(asked,[...pdf.filters,[tr('directoryPdf.names'),names&&namesText(names)]])};
    const now=read.current.report.rows.length;
    if(now&&now<=FILE_PEOPLE)return null;
    // People joined or left since the letters were counted.
    read.current=null;
    return tr(now?'directoryPdf.tooMany':'directoryPdf.nobody');
  }
  const report=()=>read.current!.report;
  async function save(){
    const at=new Date();const {filters,directory}=report();
    const file={...report(),filters:`${filters}; ${tr('directoryPdf.order')}: ${order}`};
    downloadFile(directoryFileName(directory,at),buildDirectoryPdf(file,{at,by:madeBy,logo:await loadLogo()}),'application/pdf');
  }

  const problem=who&&!people?'directoryPdf.nobody':people>FILE_PEOPLE?chosen[0]===chosen[1]?'directoryPdf.tooManyLetter':'directoryPdf.tooMany':null;
  const letter=(at:0|1,label:MessageKey)=><select className="afya-select" aria-label={tr(label)} value={chosen[at]} onChange={e=>choose(at?[chosen[0],e.target.value]:[e.target.value,chosen[1]])}>
    {LETTERS.map(l=><option key={l}>{l}</option>)}
  </select>;
  const choices=<>
    <fieldset className="afya-file-ask"><legend>{tr('directoryPdf.who')}</legend>
      <label className="afya-file-pick"><input type="radio" name="pdf-who" checked={who==='all'} disabled={tooLong} onChange={()=>setWho('all')}/><b>{tr('directoryPdf.everyone')}</b><span>{peopleText(all)}</span></label>
      <label className="afya-file-pick"><input type="radio" name="pdf-who" checked={who==='some'} onChange={()=>setWho('some')}/><b>{tr('directoryPdf.namesFrom')}</b>{letter(0,'directoryPdf.firstLetter')}<b>{tr('directoryPdf.to')}</b>{letter(1,'directoryPdf.lastLetter')}{names&&<span>{peopleText(people)}</span>}</label>
    </fieldset>
    {tooLong&&<div className="afya-file-parts"><strong>{tr('directoryPdf.limit',{count:FILE_PEOPLE.toLocaleString('en-KE')})}</strong> {tr('directoryPdf.onePart')}<div>
      {fileParts(counts).map(part=><button key={part[0]} type="button" aria-pressed={who==='some'&&part.join()===chosen.join()} onClick={()=>choose(part)}>{namesText(part)} · {peopleUnder(counts,part).toLocaleString('en-KE')}</button>)}
    </div></div>}
    {pdf.newest&&<fieldset className="afya-file-ask"><legend>{tr('directoryPdf.order')}</legend><div className="afya-file-two">
      <label className="afya-file-pick"><input type="radio" name="pdf-order" checked={byName} onChange={()=>setByName(true)}/><b>{tr('directoryPdf.aToZ')}</b></label>
      <label className="afya-file-pick"><input type="radio" name="pdf-order" checked={!byName} onChange={()=>setByName(false)}/><b>{tr(pdf.newest)}</b></label>
    </div></fieldset>}
    <div role="status" className="afya-file-sum">{!who?tr('directoryPdf.choose'):problem?<b className="problem">{tr(problem)}</b>
      :<><b>{tr('directoryPdf.inFile')}</b> {fileText(people,names)}, {byName?tr('directoryPdf.sorted'):order.toLowerCase()}</>}</div>
  </>;

  return <ExportPasswordDialog onClose={onClose} request={{
    title:tr('directoryPdf.dialogTitle'),what:pdf.title,filters:usedFilters(pdf.filters),action:tr('directoryPdf.download'),busyAction:tr('directoryPdf.preparing'),
    choices,ready:!!people&&!problem,prepare,
    authorize:password=>recordDirectoryExport(report().directory,report().rows.length,names,password),save,
  }}/>;
}
