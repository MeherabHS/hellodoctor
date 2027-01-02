// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type {PdfImage} from './pdf';

/** The app's logo as a JPEG on white, or null when the browser cannot make one (the name is printed either way). */
export async function loadLogo():Promise<PdfImage|null>{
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
