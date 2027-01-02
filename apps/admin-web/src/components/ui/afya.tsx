// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { currentLocale, tr } from '@/lib/i18n';
import {type SmartIcon} from './smartIcons';

/** Date locale for the current language; English output is unchanged. */
export const dateLocale = () => (currentLocale() === 'sw' ? 'sw-KE' : 'en-US');
import {useEffect, useState, type CSSProperties, type ReactNode} from 'react';
import {adminFetch} from '../../lib/adminQueue.mjs';
import type {LucideIcon} from 'lucide-react';
import {ChevronDown, RefreshCw, Search} from 'lucide-react';

/** Shared building blocks for the AfyaMkononi Admin design (docs/admin-ui/ADMIN_REDESIGN_PLAN.md). */

export type Tone = 'green' | 'blue' | 'teal' | 'amber' | 'red' | 'purple' | 'neutral';
export type ChipTone = 'success' | 'warn' | 'info' | 'danger' | 'neutral' | 'purple' | 'topic' | 'outlined';

export function PageHead({title, subtitle, actions}: {title: string; subtitle?: ReactNode; actions?: ReactNode}) {
  return (
    <div className="afya-page-head">
      <div>
        <h2>{title}</h2>
        {subtitle && <p>{subtitle}</p>}
      </div>
      {actions && <div style={{display: 'flex', gap: 10, alignItems: 'center', flexWrap: 'wrap'}}>{actions}</div>}
    </div>
  );
}

export function StatTile({icon: Icon, tone, value, label, note}: {icon: SmartIcon; tone: Tone; value: ReactNode; label: string; note?: ReactNode}) {
  return (
    <div className="afya-stat">
      <div className={`afya-stat-icon afya-tone-${tone}`}><Icon size={36} /></div>
      <div style={{minWidth: 0}}>
        <div className="afya-stat-value">{value}</div>
        <div className="afya-stat-label">{label}</div>
        {note && <div className="afya-stat-note">{note}</div>}
      </div>
    </div>
  );
}

export function Chip({tone, children, title}: {tone: ChipTone; children: ReactNode; title?: string}) {
  return <span className={`afya-chip ${tone}`} title={title}>{children}</span>;
}

export function Card({title, subtitle, actions, children, padded = true}: {title?: ReactNode; subtitle?: ReactNode; actions?: ReactNode; children: ReactNode; padded?: boolean}) {
  return (
    <section className="admin-card" style={padded ? undefined : {padding: 0}}>
      {(title || actions) && (
        <div className="admin-card-header" style={padded ? undefined : {padding: '20px 22px 0'}}>
          <div>
            {title && <div className="admin-card-title">{title}</div>}
            {subtitle && <div className="admin-card-subtitle">{subtitle}</div>}
          </div>
          {actions && <div style={{display: 'flex', gap: 10, alignItems: 'center', flexWrap: 'wrap'}}>{actions}</div>}
        </div>
      )}
      {children}
    </section>
  );
}

export interface TabItem<T extends string> { id: T; label: string; count?: number }
export function Tabs<T extends string>({items, value, onChange, label}: {items: TabItem<T>[]; value: T; onChange: (id: T) => void; label: string}) {
  return (
    <div className="afya-tabs" role="tablist" aria-label={label}>
      {items.map(item => (
        <button
          key={item.id}
          type="button"
          role="tab"
          aria-selected={value === item.id}
          className={`afya-tab ${value === item.id ? 'active' : ''}`}
          onClick={() => onChange(item.id)}
        >
          {item.label}
          {item.count !== undefined && <span className="count">({item.count})</span>}
        </button>
      ))}
    </div>
  );
}

/** A few choices side by side, all in view at once: for what a page counts. `Tabs` are for the parts of a page. */
export function Segments<T extends string>({items, value, onChange, label}: {items: {id: T; label: string}[]; value: T; onChange: (id: T) => void; label: string}) {
  return <div className="afya-segments" role="group" aria-label={label}>
    {items.map(item => <button key={item.id} type="button" aria-pressed={value === item.id} onClick={() => onChange(item.id)}>{item.label}</button>)}
  </div>;
}

export interface MenuItem<T extends string> { id: T; label: string; note: string }
/** A button that opens a short list. It closes with a choice, Escape or a click elsewhere. */
export function MenuButton<T extends string>({icon: Icon, label, items, onChoose, busy = false, disabled = false}: {icon: LucideIcon; label: string; items: MenuItem<T>[]; onChoose: (id: T) => void; busy?: boolean; disabled?: boolean}) {
  const [open, setOpen] = useState(false);
  return <div className="afya-menu" onBlur={e => { if (!e.currentTarget.contains(e.relatedTarget)) setOpen(false); }} onKeyDown={e => { if (e.key === 'Escape') setOpen(false); }}>
    <button type="button" className="afya-btn-primary" aria-expanded={open} aria-busy={busy} disabled={disabled || busy} onClick={() => setOpen(o => !o)}><Icon size={16} aria-hidden /> {label} <ChevronDown size={15} aria-hidden /></button>
    {open && <div className="afya-menu-list" role="group" aria-label={label}>
      {items.map(item => <button key={item.id} type="button" onClick={() => { setOpen(false); onChoose(item.id); }}><b>{item.label}</b><span>{item.note}</span></button>)}
    </div>}
  </div>;
}

export function SearchField({value, onChange, placeholder, label, maxLength = 160}: {value: string; onChange: (v: string) => void; placeholder: string; label: string; maxLength?: number}) {
  return (
    <label className="afya-search">
      <Search size={16} color="var(--afya-faint)" aria-hidden />
      <input type="search" aria-label={label} placeholder={placeholder} value={value} maxLength={maxLength} onChange={e => onChange(e.target.value)} />
    </label>
  );
}

/** ‹ 1 2 3 › with up to five numbers around the current page; the first page is 1. */
export function Pages({text, current, pages, busy, onPage}: {text: string; current: number; pages: number; busy?: boolean; onPage: (page: number) => void}) {
  const start = Math.max(1, Math.min(current - 2, pages - 4));
  const numbers = Array.from({length: Math.min(5, pages)}, (_, i) => start + i);
  return (
    <div className="afya-pagination">
      <span>{text}</span>
      <div className="pages">
        <button type="button" className="afya-page-btn" aria-label={tr('ui.previousPage')} disabled={busy || current === 1} onClick={() => onPage(current - 1)}>‹</button>
        {numbers.map(n => (
          <button key={n} type="button" className={`afya-page-btn ${n === current ? 'active' : ''}`} aria-current={n === current ? 'page' : undefined} disabled={busy} onClick={() => onPage(n)}>{n}</button>
        ))}
        <button type="button" className="afya-page-btn" aria-label={tr('ui.nextPage')} disabled={busy || current >= pages} onClick={() => onPage(current + 1)}>›</button>
      </div>
    </div>
  );
}

export function Pagination({offset, pageSize, total, busy, onChange}: {offset: number; pageSize: number; total: number; busy?: boolean; onChange: (offset: number) => void}) {
  return <Pages text={tr('mix.showingRange', { from: total ? offset + 1 : 0, to: Math.min(offset + pageSize, total), total })} busy={busy}
    current={Math.floor(offset / pageSize) + 1} pages={Math.max(1, Math.ceil(total / pageSize))} onPage={n => onChange((n - 1) * pageSize)} />;
}

const ONE_TURN_MS = 700;
/** Reads something anew. Its arrow turns until the answer is there, once round at least. */
export function RefreshButton({onRefresh, disabled, primary}: {onRefresh: () => Promise<unknown>; disabled?: boolean; primary?: boolean}) {
  const [turning, setTurning] = useState(false);
  async function refresh() {
    setTurning(true);
    const turn = new Promise(resolve => setTimeout(resolve, ONE_TURN_MS));
    try { await onRefresh(); } catch { /* The page says so itself. */ }
    await turn;
    setTurning(false);
  }
  return <button type="button" className={primary ? 'afya-btn-primary' : 'afya-btn-secondary'} aria-busy={turning} disabled={disabled || turning} onClick={() => void refresh()}>
    <RefreshCw size={16} aria-hidden className={turning ? 'afya-turning' : undefined} /> {tr('common.refresh')}
  </button>;
}

export function EmptyState({title, children}: {title: string; children?: ReactNode}) {
  return (
    <div className="afya-empty" role="status">
      <strong>{title}</strong>
      {children}
    </div>
  );
}

/** A list or record that did not load must not look like an empty one. */
export function LoadFailed({children, onRetry}: {children: ReactNode; onRetry?: () => void}) {
  return (
    <div className="afya-login-error" role="alert" style={{marginBottom: 12}}>
      {children} {onRetry && <button type="button" className="afya-btn-secondary" onClick={onRetry}>{tr('ui.retry')}</button>}
    </div>
  );
}

/** Turns while the server works. `longer` is added when it takes more than 5 seconds. */
export function Waiting({title, longer}: {title: string; longer: string}) {
  const [late, setLate] = useState(false);
  useEffect(() => { const timer = setTimeout(() => setLate(true), 5000); return () => clearTimeout(timer); }, []);
  return (
    <div className="afya-waiting" role="status">
      <span className="afya-spinner" aria-hidden />
      <strong>{title}</strong>
      {late && <p>{longer}</p>}
    </div>
  );
}

export function Notice({tone = 'warn', title, children}: {tone?: 'warn' | 'info'; title: string; children?: ReactNode}) {
  return (
    <div className={`afya-notice ${tone === 'info' ? 'info' : ''}`} role="status">
      <div><strong>{title}</strong>{children}</div>
    </div>
  );
}

/**
 * An authenticated Admin media image (article cover, facility photo) loaded
 * through the admin request queue, so a list of thumbnails cannot exceed the
 * backend's two-request admin lane. Shown as a data URL (the CSP allows data:,
 * not blob:). Renders `fallback` while loading and when it fails.
 */
export function QueuedImage({src, alt, style, className, fallback}: {src: string; alt: string; style?: CSSProperties; className?: string; fallback: ReactNode}) {
  // Result is keyed by the source it belongs to, so a new src shows the
  // fallback until its own image arrives.
  const [result, setResult] = useState<{for: string; data: string | null; failed: boolean}>({for: '', data: null, failed: false});
  const data = result.for === src ? result.data : null;
  const failed = result.for === src && result.failed;
  useEffect(() => {
    let active = true;
    (async () => {
      try {
        const response = await adminFetch(src, {credentials: 'include', cache: 'no-store'});
        if (!response.ok || !(response.headers.get('Content-Type') ?? '').startsWith('image/')) throw new Error('image');
        const blob = await response.blob();
        const url = await new Promise<string>((resolve, reject) => {
          const reader = new FileReader();
          reader.onload = () => resolve(String(reader.result));
          reader.onerror = () => reject(reader.error);
          reader.readAsDataURL(blob);
        });
        if (active) setResult({for: src, data: url, failed: false});
      } catch {
        if (active) setResult({for: src, data: null, failed: true});
      }
    })();
    return () => { active = false; };
  }, [src]);
  // eslint-disable-next-line @next/next/no-img-element -- data URL of an authenticated same-origin image
  return data && !failed ? <img src={data} alt={alt} style={style} className={className} /> : <>{fallback}</>;
}

/** EAT date for tables, e.g. "Nov 13, 2026". */
export function eatDate(value: string | null | undefined): string {
  if (!value) return '—';
  const d = new Date(value);
  return Number.isFinite(d.getTime()) ? d.toLocaleDateString(dateLocale(), {timeZone: 'Africa/Nairobi', month: 'short', day: 'numeric', year: 'numeric'}) : '—';
}
