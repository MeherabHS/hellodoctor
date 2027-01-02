// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect, useState, type ReactNode} from 'react';
import {ChevronRight, LogOut, Menu} from 'lucide-react';
import {LanguageSwitch, tr} from '@/lib/i18n';
import {clearAdminRuntime} from '@/lib/api';
import {getMyPhoto, type AdminMe} from '@/lib/profileApi';
import {forgetSessionKey} from '@/lib/session-key';
import {useAdminNavigation} from '@/components/navigation/NavigationGuard';
import {initialsOf} from '@/components/team/AdminProfilePage';
import {pageTrail, type AdminPageId} from './AdminSidebar';
import {ThemeSwitch} from './ThemeSwitch';
import {roleOf} from '@/lib/adminTitle';

/** The signed-in Admin's photo for the account pill, and a way to load it again. */
export function useMyPhoto(): [string | null, () => void] {
  const [photo, setPhoto] = useState<string | null>(null);
  const [revision, setRevision] = useState(0);
  useEffect(() => {
    let active = true;
    getMyPhoto().then(p => { if (active) setPhoto(p); }).catch(() => { /* initials stay */ });
    return () => { active = false; };
  }, [revision]);
  return [photo, () => setRevision(v => v + 1)];
}

/** The bar above every page, the same for both Admin levels; only a Founding
 * Admin's has a search and notifications. */
export function TopBar({active, title, hint, me, photo, menuOpen, onOpenMenu, menuDot = false, onOpenProfile, search, notices}: {
  active: AdminPageId;
  /** For a page that is not in the sidebar. */
  title: string;
  hint?: string;
  me: AdminMe;
  photo: string | null;
  menuOpen: boolean;
  onOpenMenu: () => void;
  menuDot?: boolean;
  onOpenProfile: () => void;
  search?: ReactNode;
  notices?: ReactNode;
}) {
  const {requestNavigation} = useAdminNavigation();
  const trail = pageTrail(active);
  return (
    <header className="admin-topbar">
      <button type="button" className="admin-top-icon-btn admin-menu-button" aria-label={tr('common.openMenu')} aria-expanded={menuOpen} aria-controls="adminMenu" onClick={onOpenMenu}>
        <Menu size={20} aria-hidden />
        {menuDot && <span className="badge-dot" />}
      </button>
      <nav className="admin-topbar-left admin-trail" aria-label={tr('ui.breadcrumb')}>
        {trail.slice(0, -1).map(part => (
          <span key={part} className="admin-trail-part">{part}<ChevronRight size={14} aria-hidden /></span>
        ))}
        <h1 className="admin-page-title" id="adminPageHeaderTitle" title={hint}>{trail.at(-1) ?? title}</h1>
      </nav>

      <div className="admin-topbar-right">
        {search}
        <LanguageSwitch />
        <ThemeSwitch />
        {notices}
        <button
          type="button"
          className="admin-user-pill"
          title={tr('profile.open')}
          aria-label={tr('profile.open')}
          aria-current={active === 'profile' ? 'page' : undefined}
          onClick={onOpenProfile}
        >
          <div className="admin-avatar" aria-hidden>
            {/* eslint-disable-next-line @next/next/no-img-element -- a same-origin data: URL */}
            {photo ? <img src={photo} alt="" /> : initialsOf(me.email)}
          </div>
          <div style={{ display: 'flex', flexDirection: 'column', minWidth: 0 }}>
            <span className="admin-user-name">{me.email ?? tr('ui.adminAccount')}</span>
            <span className="admin-user-role">{roleOf(me)}</span>
          </div>
        </button>

        <button
          type="button"
          className="admin-top-icon-btn"
          title={tr('ui.signOut')}
          aria-label={tr('ui.signOut')}
          onClick={() => requestNavigation(async () => {
            try {
              clearAdminRuntime();
              // Without its key this browser is signed out, also when it is offline.
              await forgetSessionKey();
              const result = await fetch('/api/logout', { method: 'POST' });
              if (!result.ok) window.alert(tr('ui.signedOutLocallyServerRevocationCould'));
            } catch { window.alert(tr('ui.unableToReachTheServerServer')); }
            // A full document navigation discards the authenticated runtime.
            window.location.assign(new URL('/login', window.location.origin).href);
          })}
        >
          <LogOut size={18} aria-hidden />
        </button>
      </div>
    </header>
  );
}
