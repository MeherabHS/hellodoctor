// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { useState } from 'react';
import { Appointment } from '../lib/contracts';
import { Icon } from './Icons';
import { time } from './Queue';

/** "Ready for consultation" bar at the top of the page (it used to float over the
 * buttons in the corner, 2026-12-24): shown once per appointment when the server's own
 * join window (via consultationAction) makes it startable. Dismissals live in memory only. */
const dismissed = new Set<string>();
export function ReadyToast({ appointment: a, onStart, onDetails }: { appointment: Appointment; onStart: () => void; onDetails: () => void }) {
  const [, rerender] = useState(0);
  if (dismissed.has(a.id)) return null;
  const close = () => { dismissed.add(a.id); rerender(n => n + 1); };
  return <aside className="am-ready" role="status" aria-live="polite">
    <span className="am-stat-icon"><Icon name={a.modality === 'CHAT' ? 'chat' : 'video'} size={20}/></span>
    <p className="am-grow"><strong className="am-strong">{a.patient_display_name} is ready to be seen</strong><span className="am-muted">{a.modality === 'CHAT' ? 'Chat' : 'Video'} consultation at {time(a.start_time)}</span></p>
    <button className="am-btn primary sm" onClick={() => { close(); onStart(); }}>Start consultation</button>
    <button className="am-btn ghost sm" onClick={() => { close(); onDetails(); }}>Details</button>
    <button className="am-close" aria-label="Dismiss" onClick={close}><Icon name="close" size={16}/></button>
  </aside>;
}
