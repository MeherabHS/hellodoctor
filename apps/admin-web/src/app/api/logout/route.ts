// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { NextResponse } from 'next/server';
import { endSession } from '@/lib/session';

export async function POST() {
  const headers = { 'Cache-Control': 'private, no-store' };
  if (await endSession()) return NextResponse.json({ success: true }, { headers });
  return NextResponse.json({ success: false, error: 'Signed out locally. Server revocation could not be confirmed.' }, { status: 503, headers });
}
