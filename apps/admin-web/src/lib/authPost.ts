// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { tr } from './i18n/core.ts';
import { authErrorMessage } from './i18n/apiErrors.ts';
import { waitUntil } from './code-step.ts';

export interface AuthPostResult {
  ok: boolean;
  /** 0 when the server could not be reached. */
  status: number;
  /** Until when to wait after too many tries, else 0. */
  waitUntil: number;
  /** Server JSON; each caller checks the fields it uses. */
  data: any;
  error: string;
  /** True when the server could not be reached at all (no answer). */
  unreachable: boolean;
}

/** POST for the signed-out pages (password reset, invitation). Never throws:
 *  a network failure comes back as `unreachable` with a message, so a page
 *  can show it and unlock its buttons (bug audit AW-15: those pages stayed
 *  stuck on "busy" when the request itself failed). */
export async function authPost(path: string, body: Record<string, unknown>, fetchImpl: typeof fetch = fetch): Promise<AuthPostResult> {
  let res: Response;
  try {
    res = await fetchImpl(path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), cache: 'no-store', credentials: 'same-origin' });
  } catch {
    return { ok: false, status: 0, waitUntil: 0, data: undefined, error: tr('ui.couldNotReachTheServerPlease'), unreachable: true };
  }
  const json = await res.json().catch(() => null);
  return { ok: res.ok && json?.success === true, status: res.status, waitUntil: waitUntil(res), data: json?.data, error: authErrorMessage(res.status, json?.error, tr('ui2.somethingWentWrongPleaseTryAgain')), unreachable: false };
}

type Kind = 'sign-in' | 'reset' | 'new-password';
/** The step this browser was on when the page was refreshed or its tab closed:
 * waiting for an emailed code that still works, or choosing a new password. */
export async function waitingCode(...kinds: Kind[]): Promise<{ kind: Kind; email: string; ends: number } | null> {
  try {
    const json = await (await fetch('/api/login/waiting', { cache: 'no-store' })).json();
    return kinds.includes(json?.data?.kind) ? json.data : null;
  } catch { return null; }
}
/** "Use a different account" or email. */
export function forgetWaitingCode() {
  void fetch('/api/login/waiting', { method: 'DELETE' }).catch(() => undefined);
}
