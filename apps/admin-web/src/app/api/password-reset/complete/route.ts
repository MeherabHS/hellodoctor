// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { NextRequest } from 'next/server';
import { readAuthBody, AuthBodyError } from '@/lib/turnstile';
import { fail, forward } from '../../_public/forward';
import { browserKeyOf, dropWaitingCode, waitingCode } from '@/lib/session';
import { PROOF_REFUSED } from '@/lib/session-seal';

// Step 3 (public): set the new password, only in the browser that entered the
// code. The authorization is consumed once; every existing session for the
// account is signed out by the backend.
export async function POST(req: NextRequest) {
  let body: Record<string, unknown>;
  try { body = await readAuthBody(req); }
  catch (error) { return fail('Invalid request.', error instanceof AuthBodyError ? error.status : 400); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) return fail('Invalid request.', 400);
  const { new_password } = body;
  const kept = await waitingCode();
  if (kept?.kind !== 'new-password' || !kept.token) return fail('This reset session has expired. Please start again.', 401);
  const browserKey = browserKeyOf(req);
  if (typeof browserKey !== 'string') return browserKey;
  if (browserKey !== kept.key) return fail('This browser has to confirm the request.', PROOF_REFUSED);
  if (typeof new_password !== 'string' || new_password.length < 8 || new_password.length > 128) return fail('Use a password of 8 to 128 characters.', 422);
  const res = await forward('password-reset/complete', { reset_authorization: kept.token, new_password });
  // Used, or no longer accepted: either way this step is over.
  if (res.ok || res.status === 401) await dropWaitingCode();
  return res;
}
