// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect, useState} from 'react';
import {Eye} from 'lucide-react';
import {useT} from '@/lib/i18n';

const STAMP = new Intl.DateTimeFormat('en-GB', {timeZone: 'Africa/Nairobi', day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false});
/** Enough to fill a 4K screen; what does not fit is cut off. */
const ROWS = Array.from({length: 16}, (_, i) => i);
const COLUMNS = Array.from({length: 12}, (_, i) => i);

/**
 * Over every page of a Content Admin (product owner, 2026-12-28): who is
 * looking and when, faintly across the page, and nothing at all while they are
 * in another window. No website can stop a screenshot; a picture taken of this
 * page says whose it is. Printing is off in globals.css (`.admin-view-only`).
 */
export function ScreenGuard({who}: {who: string}) {
  const {t} = useT();
  const [stamp, setStamp] = useState(() => STAMP.format(new Date()));
  const [away, setAway] = useState(() => !document.hasFocus());
  useEffect(() => {
    const look = () => { setAway(!document.hasFocus()); setStamp(STAMP.format(new Date())); };
    // The browser says where the focus went only after the event. A video on
    // the page takes it from the page but not from the window, so the window is
    // also looked at every second.
    const soon = () => { look(); setTimeout(look, 0); };
    const timer = setInterval(look, 1000);
    window.addEventListener('blur', soon);
    window.addEventListener('focus', soon);
    document.addEventListener('visibilitychange', soon);
    return () => {
      clearInterval(timer);
      window.removeEventListener('blur', soon);
      window.removeEventListener('focus', soon);
      document.removeEventListener('visibilitychange', soon);
    };
  }, []);
  return <>
    <div className="admin-watermark" aria-hidden>
      {ROWS.map(row => <div key={row}>{COLUMNS.map(column => <b key={column}>{who} · {stamp}</b>)}</div>)}
    </div>
    {away && <button type="button" className="admin-away" onClick={() => setAway(false)}>
      <span className="admin-away-icon"><Eye size={28} aria-hidden /></span>
      <strong>{t('away.hidden')}</strong>
      <span>{t('away.goOn')}</span>
    </button>}
  </>;
}
