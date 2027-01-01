// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { NextRequest, NextResponse } from 'next/server';
import { readAuthBody, AuthBodyError } from '@/lib/turnstile';
import { NO_STORE, fail, forward } from '../../_public/forward';
import { browserKeyOf, dropWaitingCode, keepWaitingCode } from '@/lib/session';

// Step 2 (public): exchange the emailed 6-digit code for a short-lived,
// single-use reset authorization. It stays in a sealed cookie for this browser
// and never reaches the page, so a refresh does not lose the step.
export async function POST(req: NextRequest) {
  let body: Record<string, unknown>;
  try { body = await readAuthBody(req); }
  catch (error) { return fail('Invalid request.', error instanceof AuthBodyError ? error.status : 400); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) return fail('Invalid request.', 400);
  const email = typeof body.email === 'string' ? body.email.trim() : '';
  const code = typeof body.otp_code === 'string' ? body.otp_code.trim() : '';
  if (!email || email.length > 254 || !/^[0-9]{6}$/.test(code)) return fail('Enter the 6-digit code from the email.', 422);
  // Checked before the code is used up: the browser may have to sign again.
  const browserKey = browserKeyOf(req);
  if (typeof browserKey !== 'string') return browserKey;
  const res = await forward('password-reset/verify-otp', { email, otp_code: code });
  // Too many wrong codes: this one is over.
  if (res.status === 429) await dropWaitingCode();
  if (!res.ok) return res;
  const { data } = await res.json();
  if (typeof data?.reset_authorization !== 'string') return fail('This request could not be completed.', 502);
  await keepWaitingCode({ kind: 'new-password', email, token: data.reset_authorization }, browserKey, Math.min(900, Math.max(60, Number(data.expires_in) || 600)) * 1000);
  return NextResponse.json({ success: true, data: { verified: true } }, { headers: NO_STORE });
}
