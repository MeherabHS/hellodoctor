// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {NextRequest,NextResponse} from 'next/server';
import {backendHeaders,backendUrl,withAdminSession} from '@/lib/session';

// The public YouTube thumbnail for a video id, fetched server-side so the
// Admin can use it as a video's cover (the browser's CSP allows only this
// origin). Admins with a session the backend accepts only; the id is the only input and is strictly
// validated, so this cannot be used to fetch anything else.
const MAX_BYTES=2*1024*1024;
export async function GET(req:NextRequest,{params}:{params:Promise<{id:string}>}){
  const {id}=await params;
  if(!/^[A-Za-z0-9_-]{11}$/.test(id))return NextResponse.json({error:'Invalid video id.'},{status:400});
  // The backend confirms the session belongs to an active Admin before
  // anything is fetched (bug audit AW-19: any cookie value used to pass).
  const check=await withAdminSession(req,async access=>fetch(`${backendUrl()}/api/v1/admin/me`,{
    headers:{...(await backendHeaders()),Authorization:`Bearer ${access}`,'X-Client-Type':'ADMIN_WEB'},
    cache:'no-store',redirect:'error',signal:AbortSignal.timeout(15000),
  })).catch(()=>new Response(null,{status:502}));
  if(!check.ok){
    const status=[401,403,428,503].includes(check.status)?check.status:502;
    return NextResponse.json({error:status===401||status===403?'Sign in required.':'Could not confirm the session. Try again.'},{status,headers:{'Cache-Control':'private, no-store'}});
  }
  for(const size of ['maxresdefault','hqdefault']){
    try{
      const res=await fetch(`https://i.ytimg.com/vi/${id}/${size}.jpg`,{cache:'no-store',redirect:'error',signal:AbortSignal.timeout(8000)});
      if(!res.ok||!(res.headers.get('content-type')||'').startsWith('image/jpeg'))continue;
      const bytes=await res.arrayBuffer();
      if(!bytes.byteLength||bytes.byteLength>MAX_BYTES)continue;
      return new NextResponse(bytes,{status:200,headers:{'Content-Type':'image/jpeg','Cache-Control':'private, no-store','X-Content-Type-Options':'nosniff'}});
    }catch{/* try the next size */}
  }
  return NextResponse.json({error:'No YouTube cover found for this video.'},{status:404});
}
