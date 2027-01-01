// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Server only, and the same file in Admin Web and Doctor Web (a test compares
// them). "We emailed you a code" is a step that a refresh or a closed tab used
// to lose, while the code still worked and a new one was refused for a minute.
// It is kept in a cookie that the page cannot read and that goes with the
// browser, for as long as the code works. Never the password and never the
// code: without the emailed code it opens nothing.
import { openToken, sealToken } from './session-seal';

export type WaitingCode = { kind: 'sign-in' | 'reset'; email: string; token?: string };

/** As long as the server accepts an emailed code. */
const CODE_WORKS_MS = 300_000;
/** Nobody is signed in yet, so there is no browser key to seal it for. */
const NO_KEY = 'none';

export function sealWaitingCode(cookie: string, waiting: WaitingCode, now = Date.now()): string {
  const ends = now + CODE_WORKS_MS;
  return sealToken(cookie, NO_KEY, { token: JSON.stringify(waiting), until: ends, ends });
}

export function openWaitingCode(cookie: string, value: string | undefined, now = Date.now()): (WaitingCode & { ends: number }) | null {
  const opened = openToken(cookie, value, now);
  return opened ? { ...(JSON.parse(opened.token) as WaitingCode), ends: opened.ends } : null;
}
