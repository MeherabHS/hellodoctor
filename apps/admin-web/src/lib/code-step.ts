// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.
// The same file in Admin Web and Doctor Web (a test compares them).

import { useEffect, useState } from 'react';

/** Until when a refused request has to wait (`Retry-After`), else 0. */
export function waitUntil(response: Response, now = Date.now()): number {
  const seconds = Number(response.headers.get('Retry-After'));
  return response.status === 429 && Number.isInteger(seconds) && seconds > 0 ? now + seconds * 1000 : 0;
}

/** 42 as "0:42", 669 as "11:09", 7200 as "2:00:00". */
export function waitTime(seconds: number): string {
  const two = (n: number) => String(n).padStart(2, '0');
  const minutes = Math.floor(seconds / 60);
  return minutes < 60 ? `${minutes}:${two(seconds % 60)}` : `${Math.floor(minutes / 60)}:${two(minutes % 60)}:${two(seconds % 60)}`;
}

/** Counts down to `until` once a second; 0 when it is over. Give the component
 * `until` as its key, so a new wait starts with the time of now. */
export function useSecondsLeft(until: number): number {
  const [now, setNow] = useState(() => Date.now());
  const left = Math.max(0, Math.ceil((until - now) / 1000));
  const over = left === 0;
  useEffect(() => {
    if (over) return;
    const timer = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(timer);
  }, [over]);
  return left;
}
