// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useState} from 'react';
import {Download} from 'lucide-react';
import {tr} from '@/lib/i18n';
import type {LetterCounts} from '../../lib/directoryFile';
import {DirectoryPdfDialog,type DirectoryPdf} from './DirectoryPdfDialog';

/** "Download PDF" for one of the three directories: counts the letters, then opens the window with the choices. */
export function DirectoryPdfButton({count,pdf,madeBy}:{count:number;pdf:DirectoryPdf;madeBy?:string|null}){
  const [counts,setCounts]=useState<LetterCounts|null>(null);
  const [counting,setCounting]=useState(false);const [failed,setFailed]=useState(false);

  async function open(){
    if(!count||counts||counting)return;
    setCounting(true);setFailed(false);
    try{setCounts(await pdf.letters());}catch{setFailed(true);}finally{setCounting(false);}
  }

  return <>
    <button type="button" className="afya-btn-secondary" disabled={!count||counting} title={count?undefined:tr('directoryPdf.nothing')} onClick={()=>void open()}>
      <Download size={16} aria-hidden/>{tr(counting?'directoryPdf.preparing':'directoryPdf.download')}
    </button>
    {failed&&<span className="afya-login-error" role="alert">{tr('directoryPdf.notMade')}</span>}
    {counts&&<DirectoryPdfDialog pdf={pdf} counts={counts} madeBy={madeBy} onClose={()=>setCounts(null)}/>}
  </>;
}
