// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {tr} from './i18n/core.ts';
import type {AdminLevel} from './teamApi.ts';

/** What an Admin does in the organisation. Only a name: the level alone decides what they may do. */
export const ADMIN_TITLES = ['TECHNOLOGY_MANAGER', 'IT_ADMIN'] as const;
export type AdminTitle = (typeof ADMIN_TITLES)[number];

export const titleName = (title: AdminTitle) => tr(title === 'IT_ADMIN' ? 'team.itAdmin' : 'team.technologyManager');
export const levelName = (level: AdminLevel) => tr(level === 'CONTENT' ? 'team.content' : 'team.founding');
/** On every PDF an Admin downloads: who it was, for whoever finds it later. A very long name is cut, never the email. */
export function signedBy({full_name, email}: {full_name?: string | null; email: string | null}): string | null {
  const name = full_name && full_name.length > 40 ? `${full_name.slice(0, 39).trimEnd()}…` : full_name;
  return name && email ? `${name} (${email})` : name || email;
}
/** Under the Admin's email in the top bar. */
export const roleOf = (me: {level: AdminLevel; title?: AdminTitle | null}) => (me.title ? titleName(me.title) : levelName(me.level));
