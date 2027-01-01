// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { NextResponse } from 'next/server';
import { NO_STORE } from '../../_public/forward';
import { dropWaitingCode, waitingCode } from '@/lib/session';

export const dynamic = 'force-dynamic';

/** Whether this browser is waiting for an emailed code or choosing a new
 * password, for a page that was refreshed or opened again. The sign-in token
 * and the reset authorization stay in the cookie. */
export async function GET() {
  const waiting = await waitingCode();
  return NextResponse.json({ success: true, data: waiting && { kind: waiting.kind, email: waiting.email, ends: waiting.ends } }, { headers: NO_STORE });
}

/** "Use a different account". */
export async function DELETE() {
  await dropWaitingCode();
  return NextResponse.json({ success: true, data: null }, { headers: NO_STORE });
}
