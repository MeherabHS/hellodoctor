// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';

import { tr } from '@/lib/i18n';
import { useSecondsLeft, waitTime } from '@/lib/code-step';

/** Why it did not work. After too many tries the wait is counted down.
 * `locked`: too many wrong passwords, which a new password ends. */
export function AuthError({ error, until, locked = false }: { error: string | null; until: number; locked?: boolean }) {
  const left = useSecondsLeft(until);
  if (!error) return null;
  // A screen reader says it once, not every second.
  if (left > 0) return <div className="afya-login-error" role="timer">{tr(locked ? 'ui2.signInPaused' : 'ui2.waitBeforeTrying', { time: waitTime(left) })}</div>;
  return <div className="afya-login-error" role="alert">{until ? tr('ui2.tryAgainNow') : error}</div>;
}

/** The page was refreshed on the code step, and the code still works. */
export function StillWorks({ until }: { until: number }) {
  return useSecondsLeft(until) > 0 ? <p className="afya-login-still" role="status">{tr('ui2.codeStillWorks')}</p> : null;
}
