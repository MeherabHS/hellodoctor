// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/**
 * Light or dark (product owner, 2027-01-02): the computer's own setting, until
 * this browser is told otherwise. Kept in a cookie, so the server already
 * sends the right colours and nothing flashes. Never stored on the account.
 */
export type Theme = 'light' | 'dark';
export const THEME_COOKIE = 'afya_admin_theme';

export const normalizeTheme = (value?: string | null): Theme | undefined => (value === 'light' || value === 'dark' ? value : undefined);

const system = () => window.matchMedia('(prefers-color-scheme: dark)');

export function currentTheme(): Theme {
  return normalizeTheme(document.documentElement.dataset.theme) ?? (system().matches ? 'dark' : 'light');
}

/** Back to what the computer has anyway: this browser then follows it again. */
export function chooseTheme(theme: Theme) {
  const own = theme !== (system().matches ? 'dark' : 'light');
  if (own) document.documentElement.dataset.theme = theme;
  else delete document.documentElement.dataset.theme;
  const secure = location.protocol === 'https:' ? '; secure' : '';
  document.cookie = `${THEME_COOKIE}=${own ? theme : ''}; path=/; max-age=${own ? 31536000 : 0}; samesite=lax${secure}`;
  window.dispatchEvent(new Event('afya-theme'));
}

const toggleTheme = () => chooseTheme(currentTheme() === 'dark' ? 'light' : 'dark');

/**
 * The other colours open as a circle from the switch. The browser draws it from
 * two pictures of the page, without asking anybody. Where it cannot, or for
 * somebody who wants less motion, they change at once.
 */
export function switchTheme(from: { x: number; y: number }) {
  if (!document.startViewTransition || window.matchMedia('(prefers-reduced-motion: reduce)').matches) { toggleTheme(); return; }
  const { x, y } = from;
  const far = Math.hypot(Math.max(x, innerWidth - x), Math.max(y, innerHeight - y));
  document.startViewTransition(toggleTheme).ready.then(() => document.documentElement.animate(
    { clipPath: [`circle(0 at ${x}px ${y}px)`, `circle(${far}px at ${x}px ${y}px)`] },
    { duration: 650, easing: 'cubic-bezier(0.45, 0, 0.2, 1)', pseudoElement: '::view-transition-new(root)' },
  )).catch(() => { /* Pressed again meanwhile, or the tab is hidden: the colours are right anyway. */ });
}

export function onThemeChange(changed: () => void): () => void {
  const media = system();
  media.addEventListener('change', changed);
  window.addEventListener('afya-theme', changed);
  return () => { media.removeEventListener('change', changed); window.removeEventListener('afya-theme', changed); };
}
