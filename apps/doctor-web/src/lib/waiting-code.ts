// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Server only, and the same file in Admin Web and Doctor Web (a test compares
// them). "We emailed you a code" is a step that a refresh or a closed tab used
// to lose, while the code still worked and a new one was refused for a minute.
// It is kept in a cookie that the page cannot read and that goes with the
// browser, for as long as the code works. Never the password and never the
// code: without the emailed code it opens nothing.
// Once a reset code was right, the next step is kept the same way. That one can
// set a password, so it is sealed for the browser key that entered the code. An
// Admin invitation that was opened is kept in that same way.
import { openToken, sealToken } from './session-seal';

export type WaitingCode = { kind: 'sign-in' | 'reset' | 'new-password' | 'invite'; email: string; token?: string; wrong?: number };

/** As long as the server accepts an emailed code. */
const CODE_WORKS_MS = 300_000;
/** The server ends a code at the fifth wrong try. */
const TRIES = 5;
/** Nobody is signed in yet, so there is no browser key to seal it for. */
const NO_KEY = 'none';

export function sealWaitingCode(cookie: string, waiting: WaitingCode, browserKey = NO_KEY, lasts = CODE_WORKS_MS): string {
  const ends = Date.now() + lasts;
  return sealToken(cookie, browserKey, { token: JSON.stringify(waiting), until: ends, ends });
}

export function openWaitingCode(cookie: string, value: string | undefined): (WaitingCode & { ends: number; key: string }) | null {
  const opened = openToken(cookie, value);
  return opened ? { ...(JSON.parse(opened.token) as WaitingCode), ends: opened.ends, key: opened.key } : null;
}

/** What is left of the step after an answer that refused the code: null when the
 * code is dead or the account locked. The server answers a wrong code and a dead
 * one alike (401), so the wrong tries are counted here. */
export function sealAfterRefusal(cookie: string, value: string | undefined, status: number): string | null {
  const waiting = openWaitingCode(cookie, value);
  if (!waiting || status === 403 || status === 429) return null;
  if (status !== 401) return value!;
  const { kind, email, token, ends, key } = waiting, wrong = (waiting.wrong ?? 0) + 1;
  return wrong < TRIES ? sealToken(cookie, key, { token: JSON.stringify({ kind, email, token, wrong }), until: ends, ends }) : null;
}
