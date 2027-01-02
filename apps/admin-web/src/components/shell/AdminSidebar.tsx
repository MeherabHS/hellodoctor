// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect, useRef, useState, type ReactNode} from 'react';
import {BookIcon, CampaignIcon, CareIcon, ResultsIcon, SafetyIcon, type SmartIcon, TeamIcon} from '@/components/ui/smartIcons';
import {ChevronDown, Users, X} from 'lucide-react';
import {tr, useT, type MessageKey} from '@/lib/i18n';
import type {Tone} from '@/components/ui/afya';

/** Every page the Admin shell can show. Ids are unchanged from the old shell. */
export type AdminPageId =
  | 'doctors'
  | 'command'
  | 'slots'
  | 'patients'
  | 'verification'
  | 'peers'
  | 'peerDirectory'
  | 'compliance'
  | 'logs'
  | 'grievances'
  | 'dataRequests'
  | 'campaigns'
  | 'blogs'
  | 'facilities'
  | 'quizzes'
  | 'videos'
  | 'topics'
  | 'team'
  | 'activity'
  /** The signed-in Admin's own profile; opened from the top-bar account pill, not the sidebar. */
  | 'profile';

export type NavBadgeTone = 'amber' | 'blue' | 'red' | 'green' | 'muted';
export interface NavBadge { label: string; tone: NavBadgeTone; title?: string }

interface NavLeaf { id: AdminPageId; label: MessageKey }
interface NavGroup { key: string; label: MessageKey; icon: SmartIcon; tone: Tone; pages: NavLeaf[] }

/**
 * Merged navigation from the five Admin boards (docs/admin-ui/ADMIN_REDESIGN_PLAN.md).
 * Users, Reports and Resources are not listed: no pages exist behind them.
 */
export const ADMIN_NAV: NavGroup[] = [
  {key: 'dashboard', label: 'nav.dashboard', icon: ResultsIcon, tone: 'teal', pages: [{id: 'command', label: 'nav.dashboard'}]},
  {
    key: 'people',
    label: 'nav.people',
    icon: CareIcon, tone: 'purple',
    pages: [
      {id: 'patients', label: 'nav.patients'},
      {id: 'doctors', label: 'nav.doctors'},
      {id: 'verification', label: 'nav.verification'},
      {id: 'peers', label: 'nav.peers'},
      {id: 'peerDirectory', label: 'nav.peerDirectory'},
    ],
  },
  {
    key: 'operations',
    label: 'nav.operations',
    icon: SafetyIcon, tone: 'blue',
    pages: [
      {id: 'slots', label: 'nav.slots'},
      {id: 'logs', label: 'nav.logs'},
      {id: 'grievances', label: 'nav.grievances'},
      {id: 'dataRequests', label: 'nav.dataRequests'},
      {id: 'compliance', label: 'nav.compliance'},
    ],
  },
  {
    key: 'content',
    label: 'nav.content',
    icon: BookIcon, tone: 'amber',
    pages: [
      {id: 'blogs', label: 'nav.blogs'},
      {id: 'videos', label: 'nav.videos'},
      {id: 'quizzes', label: 'nav.quizzes'},
      {id: 'topics', label: 'nav.topics'},
      {id: 'facilities', label: 'nav.facilities'},
    ],
  },
  {key: 'campaigns', label: 'nav.campaigns', icon: CampaignIcon, tone: 'red', pages: [{id: 'campaigns', label: 'nav.campaigns'}]},
  {key: 'team', label: 'nav.team', icon: TeamIcon, tone: 'neutral', pages: [{id: 'team', label: 'nav.admins'}, {id: 'activity', label: 'nav.activity'}]},
];

/** The groups a Content Admin sees (product owner, 2026-12-28), open from the start. */
export const CONTENT_ADMIN_GROUPS = ['dashboard', 'content'];

/** Breadcrumb for the top bar: [group, page], or [page] for single-page groups. */
export function pageTrail(page: AdminPageId): string[] {
  const group = ADMIN_NAV.find(g => g.pages.some(p => p.id === page));
  const leaf = group?.pages.find(p => p.id === page);
  if (!group || !leaf) return [];
  return group.pages.length === 1 ? [tr(group.label)] : [tr(group.label), tr(leaf.label)];
}

export function groupOf(page: AdminPageId): string {
  return ADMIN_NAV.find(g => g.pages.some(p => p.id === page))?.key ?? 'dashboard';
}

export function AdminSidebar({
  active,
  onNavigate,
  badges,
  groupBadges,
  menuOpen = false,
  onCloseMenu,
  footer,
  only,
}: {
  active: AdminPageId;
  onNavigate: (page: AdminPageId) => void;
  badges?: Partial<Record<AdminPageId, NavBadge>>;
  groupBadges?: Partial<Record<string, NavBadge>>;
  /** On a phone the sidebar is a menu over the page; it does nothing on a wide screen. */
  menuOpen?: boolean;
  onCloseMenu?: () => void;
  /** Shown at the end of the phone menu only. */
  footer?: ReactNode;
  /** Keys of the groups to show; all of them without it. */
  only?: string[];
}) {
  const {t} = useT();
  const closeButton = useRef<HTMLButtonElement>(null);
  const close = useRef(onCloseMenu);
  useEffect(() => { close.current = onCloseMenu; });
  // While the menu is open the page behind it cannot be reached; closing gives the focus back.
  useEffect(() => {
    if (!menuOpen) return;
    const before = document.activeElement as HTMLElement | null;
    const page = document.getElementById('adminMain');
    const wide = window.matchMedia('(min-width: 901px)');
    const shut = () => close.current?.();
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') shut(); };
    page?.setAttribute('inert', '');
    closeButton.current?.focus();
    document.addEventListener('keydown', onKey);
    wide.addEventListener('change', shut);
    return () => {
      document.removeEventListener('keydown', onKey);
      wide.removeEventListener('change', shut);
      page?.removeAttribute('inert');
      before?.focus();
    };
  }, [menuOpen]);
  const activeGroup = groupOf(active);
  // The active page's group is always open; others open on demand.
  const [open, setOpen] = useState<Record<string, boolean>>(() => Object.fromEntries((only ?? []).map(key => [key, true])));
  const isOpen = (key: string) => key === activeGroup || open[key] === true;

  return (
    <>
    {menuOpen && <div className="admin-menu-backdrop" onClick={onCloseMenu} />}
    <aside id="adminMenu" className={`admin-sidebar ${menuOpen ? 'open' : ''}`} aria-label={t('common.adminNavigation')}>
      <div className="admin-sidebar-header">
        {/* eslint-disable-next-line @next/next/no-img-element -- static same-origin asset */}
        <img src="/brand/afya_logo_white.png" alt="" />
        <div style={{display: 'flex', flexDirection: 'column'}}>
          <span className="admin-brand-name">AfyaMkononi</span>
          <span className="admin-brand-role">{t('common.admin')}</span>
        </div>
        <button ref={closeButton} type="button" className="admin-menu-close" aria-label={t('common.closeMenu')} onClick={onCloseMenu}><X size={20} aria-hidden /></button>
      </div>

      <nav className="admin-sidebar-nav">
        {ADMIN_NAV.filter(group => !only || only.includes(group.key)).map(group => {
          const Icon = group.icon;
          if (group.pages.length === 1) {
            const page = group.pages[0];
            const badge = badges?.[page.id];
            return (
              <button
                key={group.key}
                type="button"
                id={`adminNav-${page.id}`}
                className={`admin-nav-item ${active === page.id ? 'active' : ''}`}
                aria-current={active === page.id ? 'page' : undefined}
                onClick={() => onNavigate(page.id)}
              >
                <span className={`afya-stat-icon afya-tone-${group.tone}`}><Icon size={23} /></span>
                <span>{t(group.label)}</span>
                {badge && <span className={`admin-nav-badge ${badge.tone}`} title={badge.title}>{badge.label}</span>}
              </button>
            );
          }
          const expanded = isOpen(group.key);
          const groupBadge = groupBadges?.[group.key];
          return (
            <div key={group.key}>
              <button
                type="button"
                className={`admin-nav-item ${activeGroup === group.key && !expanded ? 'active' : ''} ${activeGroup === group.key ? 'group-active' : ''}`}
                aria-expanded={expanded}
                aria-controls={`adminNavGroup-${group.key}`}
                onClick={() => setOpen(prev => ({...prev, [group.key]: !isOpen(group.key)}))}
              >
                <span className={`afya-stat-icon afya-tone-${group.tone}`}><Icon size={23} /></span>
                <span>{t(group.label)}</span>
                {groupBadge && !expanded && <span className={`admin-nav-badge ${groupBadge.tone}`} title={groupBadge.title}>{groupBadge.label}</span>}
                <ChevronDown size={16} className="admin-nav-chevron" aria-hidden style={groupBadge && !expanded ? {marginLeft: 6} : undefined} />
              </button>
              {expanded && (
                <div className="admin-nav-sub" id={`adminNavGroup-${group.key}`}>
                  {group.pages.map(page => {
                    const badge = badges?.[page.id];
                    return (
                      <button
                        key={page.id}
                        type="button"
                        id={`adminNav-${page.id}`}
                        className={`admin-nav-subitem ${active === page.id ? 'active' : ''}`}
                        aria-current={active === page.id ? 'page' : undefined}
                        onClick={() => onNavigate(page.id)}
                      >
                        <span>{t(page.label)}</span>
                        {badge && <span className={`admin-nav-badge ${badge.tone}`} title={badge.title}>{badge.label}</span>}
                      </button>
                    );
                  })}
                </div>
              )}
            </div>
          );
        })}
      </nav>
      {footer && <div className="admin-menu-footer">{footer}</div>}
    </aside>
    </>
  );
}
