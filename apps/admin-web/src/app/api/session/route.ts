// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {NextRequest,NextResponse} from 'next/server';
import {backendHeaders,backendUrl,setSessionMarker,withAdminSession} from '@/lib/session';

// Migration/return-visit recovery for browsers whose old short-lived shell marker
// expired. The response never includes credentials or upstream Admin data.
export async function GET(req:NextRequest){
  const response=await withAdminSession(async token=>fetch(`${backendUrl()}/api/v1/admin/overview`,{
    headers:{...(await backendHeaders()),Authorization:`Bearer ${token}`,'X-Client-Type':'ADMIN_WEB'},
    cache:'no-store',redirect:'error',signal:AbortSignal.timeout(15000),
  }));
  if(response.ok){
    await setSessionMarker();
    return NextResponse.redirect(new URL('/',process.env.ADMIN_WEB_ORIGIN||req.url),{headers:{'Cache-Control':'private, no-store'}});
  }
  if(response.status===401||response.status===403)return NextResponse.redirect(new URL('/login',process.env.ADMIN_WEB_ORIGIN||req.url),{headers:{'Cache-Control':'private, no-store'}});
  // The browser arrives here as a page, so an outage gets a page, not raw
  // JSON (bug audit AW-21). Cookies are kept: an outage is not a sign-out.
  return new NextResponse(UNAVAILABLE_PAGE,{status:response.status>=500?response.status:502,headers:{'Content-Type':'text/html; charset=utf-8','Cache-Control':'private, no-store','X-Content-Type-Options':'nosniff'}});
}

const UNAVAILABLE_PAGE=`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>AfyaMkononi Admin</title></head>
<body><main><h1>The Admin service is not available right now</h1><p>Your session was not changed. Please try again in a moment.</p>
<p lang="sw">Huduma ya Admin haipatikani kwa sasa. Tafadhali jaribu tena baada ya muda mfupi.</p>
<p><a href="/api/session">Try again</a> · <a href="/login">Sign in</a></p></main></body></html>`;
