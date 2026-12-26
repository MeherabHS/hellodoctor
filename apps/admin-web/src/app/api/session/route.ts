// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {NextRequest,NextResponse} from 'next/server';
import {endSession,SESSION_MARKER} from '@/lib/session';
import {pageIsOpen} from '@/lib/open-page';

// The middleware sends a page visit here when no page was open any more: the
// browser was closed or the computer was off. A browser that brings back its
// last session also brings back the cookies, so they are ended here, on the
// server too, and the Admin signs in again (docs/AUTH_SECURITY.md 2.2).
export async function GET(req:NextRequest){
  // A link on another website may lead here too: it must not end a session in use.
  const inUse=pageIsOpen(req.cookies.get(SESSION_MARKER)?.value);
  if(!inUse)await endSession();
  return NextResponse.redirect(new URL(inUse?'/':'/login',process.env.ADMIN_WEB_ORIGIN||req.url),{headers:{'Cache-Control':'private, no-store'}});
}
