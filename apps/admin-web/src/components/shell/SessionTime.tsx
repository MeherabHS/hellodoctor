// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect, useState} from 'react';
import {Clock, X} from 'lucide-react';
import {useT} from '@/lib/i18n';
import {keepSessionOpen} from '@/lib/session-key';

const WARNING_MS = 15 * 60 * 1000;
/** A closed notice comes back once, this long before the end. */
const LAST_MS = 5 * 60 * 1000;

/** Keeps the session of an open Admin page alive, and says so in time when its
 * 6 hours are nearly over (docs/AUTH_SECURITY.md 2.2). */
export function SessionTime() {
  const {t} = useT();
  const [notice, setNotice] = useState<{endsAt: number; last: boolean} | null>(null);
  const [closed, setClosed] = useState<'' | 'first' | 'last'>('');
  useEffect(() => keepSessionOpen('/api/alive',
    (ends, now) => setNotice(ends - now <= WARNING_MS ? {endsAt: ends, last: ends - now <= LAST_MS} : null),
    () => window.location.assign(new URL('/login', window.location.origin).href)), []);
  if (!notice || closed === (notice.last ? 'last' : 'first')) return null;
  const time = new Date(notice.endsAt).toLocaleTimeString('en-GB', {timeZone: 'Africa/Nairobi', hour: '2-digit', minute: '2-digit'});
  return <div className="afya-session-ends" role="status">
    <Clock size={16} aria-hidden/><span>{t('session.endsSoon', {time})}</span>
    <button type="button" aria-label={t('common.close')} onClick={() => setClosed(notice.last ? 'last' : 'first')}><X size={16} aria-hidden/></button>
  </div>;
}
