// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { NextRequest } from 'next/server';
import { readAuthBody, AuthBodyError, verifyChallenge } from '@/lib/turnstile';
import { fail, forward } from '../../_public/forward';
import { browserKeyOf, waitingCode } from '@/lib/session';
import { PROOF_REFUSED } from '@/lib/session-seal';

// Public: accept an Admin invitation (sets phone number and password), only in
// the browser that opened the link. Same browser challenge as Admin sign-in; the
// backend validates everything again. The step is kept afterwards: when this
// answer gets lost, a retry or a refresh still finds out that it worked.
export async function POST(req: NextRequest) {
  let body: Record<string, unknown>;
  try { body = await readAuthBody(req); }
  catch (error) { return fail('Invalid request.', error instanceof AuthBodyError ? error.status : 400); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) return fail('Invalid request.', 400);
  const { phone_number, password } = body;
  const kept = await waitingCode();
  if (kept?.kind !== 'invite' || !kept.token) return fail('This invitation link is invalid or has expired.', 401);
  const browserKey = browserKeyOf(req);
  if (typeof browserKey !== 'string') return browserKey;
  if (browserKey !== kept.key) return fail('This browser has to confirm the request.', PROOF_REFUSED);
  if (typeof phone_number !== 'string' || !/^\+?[0-9 ()-]{9,20}$/.test(phone_number)) return fail('Enter a valid Kenyan phone number.', 422);
  if (typeof password !== 'string' || password.length < 8 || password.length > 128) return fail('Use a password of 8 to 128 characters.', 422);
  const challenge = await verifyChallenge(body.turnstile_token, 'admin_invite', {
    environment: process.env.ENVIRONMENT, origin: process.env.ADMIN_WEB_ORIGIN, secret: process.env.TURNSTILE_SECRET_KEY,
  });
  if (!challenge.ok) return fail("We couldn't verify this browser. Please try again.", challenge.status);
  return forward('admin/invitations/accept', { token: kept.token, phone_number, password });
}
