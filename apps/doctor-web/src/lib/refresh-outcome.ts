// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/** What an answer of `/auth/refresh` says about the session. A busy or failing
 * server says nothing about it, so the doctor stays signed in. */
export function refreshOutcome(status: number): 'renewed' | 'ended' | 'unavailable' {
  if (status >= 200 && status < 300) return 'renewed';
  return status >= 500 || status === 429 || status === 408 ? 'unavailable' : 'ended';
}
