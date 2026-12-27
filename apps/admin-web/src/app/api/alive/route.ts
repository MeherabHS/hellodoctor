// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {NextRequest} from 'next/server';
import {keepPageOpen} from '@/lib/session';

/** An open Admin page calls this every few seconds (src/lib/session-key.ts). */
export async function POST(req:NextRequest){
  const body=await req.json().catch(()=>null);
  return keepPageOpen(req,body?.hidden===true);
}
