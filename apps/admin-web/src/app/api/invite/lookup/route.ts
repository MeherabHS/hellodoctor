// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { NextRequest } from 'next/server';
import { readAuthBody, AuthBodyError } from '@/lib/turnstile';
import { TOKEN_PATTERN, fail, forward } from '../../_public/forward';
import { browserKeyOf, dropWaitingCode, keepWaitingCode, waitingCode } from '@/lib/session';

// Public: which email an open invitation is for. The link's token stays in a
// sealed cookie for this browser for as long as the invitation works: the page
// takes it out of the address bar, and a refresh used to lose it (edge cases
// 2027-01-01, EC-40).
export async function POST(req: NextRequest) {
  let body: Record<string, unknown>;
  try { body = await readAuthBody(req); }
  catch (error) { return fail('Invalid request.', error instanceof AuthBodyError ? error.status : 400); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) return fail('Invalid request.', 400);
  const browserKey = browserKeyOf(req);
  if (typeof browserKey !== 'string') return browserKey;
  const kept = body.token ? null : await waitingCode();
  const token = body.token || (kept?.kind === 'invite' && kept.key === browserKey ? kept.token : null);
  if (!token) return fail('Open the link in your invitation email again.', 404);
  if (typeof token !== 'string' || !TOKEN_PATTERN.test(token)) return fail('This invitation link is invalid or has expired.', 401);
  const res = await forward('admin/invitations/lookup', { token: token.toLowerCase() });
  if (res.ok) {
    const { data } = await res.clone().json();
    await keepWaitingCode({ kind: 'invite', email: String(data?.email), token: token.toLowerCase() }, browserKey, Math.max(0, Date.parse(data?.expires_at) - Date.now()) || undefined);
  } else if (kept && res.status === 401) await dropWaitingCode();
  return res;
}
