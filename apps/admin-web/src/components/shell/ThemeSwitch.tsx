// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useSyncExternalStore} from 'react';
import {tr} from '@/lib/i18n';
import {currentTheme, onThemeChange, switchTheme} from '@/lib/theme';

/** Dark mode on or off: the sun crosses the sky and becomes the moon. */
export function ThemeSwitch() {
  const dark = useSyncExternalStore(onThemeChange, currentTheme, () => 'light') === 'dark';
  const label = tr('common.darkMode');
  return <button type="button" role="switch" aria-checked={dark} className="afya-theme-switch" title={label} aria-label={label} onClick={e => {
    const {left, top, width, height} = e.currentTarget.getBoundingClientRect();
    switchTheme({x: left + width / 2, y: top + height / 2});
  }}><span aria-hidden /></button>;
}
