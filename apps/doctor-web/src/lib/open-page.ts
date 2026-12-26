// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// The same file in Admin Web and Doctor Web (docs/AUTH_SECURITY.md 2.2).
/** Value of the cookie that says a page is open right now. It holds no secret:
 * without it the next visit starts at the sign-in page, also in a browser that
 * brings back its last session. A hidden tab may only run its timers once a
 * minute, so it gets longer. */
export function openPageUntil(hidden: boolean, now = Date.now()): string {
  return String(now + (hidden ? 75_000 : 45_000));
}
export function pageIsOpen(value: string | undefined, now = Date.now()): boolean {
  return /^\d{13}$/.test(value ?? '') && Number(value) > now;
}
