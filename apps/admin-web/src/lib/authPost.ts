// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { tr } from './i18n/core.ts';
import { authErrorMessage } from './i18n/apiErrors.ts';

export interface AuthPostResult {
  ok: boolean;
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
    return { ok: false, data: undefined, error: tr('ui.couldNotReachTheServerPlease'), unreachable: true };
  }
  const json = await res.json().catch(() => null);
  return { ok: res.ok && json?.success === true, data: json?.data, error: authErrorMessage(res.status, json?.error, tr('ui2.somethingWentWrongPleaseTryAgain')), unreachable: false };
}
