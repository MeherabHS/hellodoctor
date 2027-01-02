// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useSyncExternalStore} from 'react';
import {Moon, Sun} from 'lucide-react';
import {tr} from '@/lib/i18n';
import {chooseTheme, currentTheme, onThemeChange} from '@/lib/theme';

export function ThemeSwitch() {
  const dark = useSyncExternalStore(onThemeChange, currentTheme, () => 'light') === 'dark';
  const label = tr(dark ? 'common.lightMode' : 'common.darkMode');
  return <button type="button" className="admin-top-icon-btn afya-theme-btn" title={label} aria-label={label} onClick={() => chooseTheme(dark ? 'light' : 'dark')}>
    {dark ? <Sun size={18} aria-hidden /> : <Moon size={18} aria-hidden />}
  </button>;
}
