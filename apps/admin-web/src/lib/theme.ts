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

export function onThemeChange(changed: () => void): () => void {
  const media = system();
  media.addEventListener('change', changed);
  window.addEventListener('afya-theme', changed);
  return () => { media.removeEventListener('change', changed); window.removeEventListener('afya-theme', changed); };
}
