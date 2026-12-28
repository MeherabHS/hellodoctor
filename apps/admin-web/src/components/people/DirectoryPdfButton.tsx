// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useState} from 'react';
import {Download} from 'lucide-react';
import {tr} from '@/lib/i18n';
import {recordDirectoryExport} from '../../lib/api';
import {buildDirectoryPdf,directoryFileName,type DirectoryReport} from '../../lib/directoryPdf';
import type {PdfImage} from '../../lib/pdf';
import {downloadFile} from '../../lib/xlsx';
import {ExportPasswordDialog,type ExportRequest} from './ExportPasswordDialog';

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
 * "Download PDF" for one of the three directories. The people and filters are
 * the ones when it is pressed: `report` is read once, then, and collects every
 * page from the server. The file is made after ExportPasswordDialog has had
 * the download recorded.
 */
export function DirectoryPdfButton({count,report,madeBy}:{count:number;report:()=>DirectoryReport|Promise<DirectoryReport>;madeBy?:string|null}){
  const [request,setRequest]=useState<ExportRequest|null>(null);
  const [collecting,setCollecting]=useState(false);const [failed,setFailed]=useState(false);

  async function open(){
    if(!count||request||collecting)return;
    setCollecting(true);setFailed(false);
    let chosen:DirectoryReport;
    try{chosen=await report();}catch{setFailed(true);return;}finally{setCollecting(false);}
    const people=chosen.rows.length;
    setRequest({
      title:tr('directoryPdf.dialogTitle'),filters:chosen.filters,action:tr('directoryPdf.download'),busyAction:tr('directoryPdf.preparing'),
      what:people===1?tr('directoryPdf.person',{title:chosen.title}):tr('directoryPdf.people',{title:chosen.title,count:people}),
      authorize:password=>recordDirectoryExport(chosen.directory,people,password),
      save:async()=>{
        const at=new Date();
        downloadFile(directoryFileName(chosen.directory,at),buildDirectoryPdf(chosen,{at,by:madeBy,logo:await loadLogo()}),'application/pdf');
      },
    });
  }

  return <>
    <button type="button" className="afya-btn-secondary" disabled={!count||collecting} title={count?undefined:tr('directoryPdf.nothing')} onClick={()=>void open()}>
      <Download size={16} aria-hidden/>{tr(collecting?'directoryPdf.preparing':'directoryPdf.download')}
    </button>
    {failed&&<span className="afya-login-error" role="alert">{tr('directoryPdf.notMade')}</span>}
    {request&&<ExportPasswordDialog request={request} onClose={()=>setRequest(null)}/>}
  </>;
}
