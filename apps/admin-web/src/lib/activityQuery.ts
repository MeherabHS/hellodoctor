// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/** Pure helpers for the Activity Log (no imports, unit-tested). */
export type ActivityArea = 'all' | 'content' | 'people' | 'operations' | 'campaigns' | 'security' | 'team';
/** A directory has its number of people and the first and last letter of their
 *  names; a page has its kind of file, period and county. */
export interface SavedFile {
  rows?: number; names?: [string, string];
  kind?: 'PDF' | 'XLSX' | 'CSV' | 'JSON'; days?: number; period?: 'all'; from?: string; to?: string; county?: string;
}
export interface ActivityItem {
  id: string;
  at: string;
  actor_role: string;
  /** Only Admins are named; patients and doctors appear by role. */
  actor_email: string | null;
  is_you: boolean;
  action: string;
  resource_type: string;
  resource_id: string | null;
  result: string;
  /** What a saved file covers. */
  file?: SavedFile | null;
}
export interface ActivityPage { items: ActivityItem[]; next_before: string | null }
export interface ActivityFilter { area: ActivityArea; search: string; mine: boolean; before: string | null; limit?: number }

/** How many events one page has. */
export const ACTIVITY_PAGE = 20;

/** Search is limited server-side to letters, digits, spaces and _. */
export const SEARCH_PATTERN = /^[A-Za-z0-9_ ]{0,80}$/;

export function activityQuery(f: ActivityFilter): string {
  const q = new URLSearchParams();
  q.set('limit', String(f.limit ?? ACTIVITY_PAGE));
  if (f.area !== 'all') q.set('area', f.area);
  const search = f.search.trim();
  if (search && SEARCH_PATTERN.test(search)) q.set('search', search);
  if (f.mine) q.set('mine', 'true');
  if (f.before) q.set('before', f.before);
  return q.toString();
}

/** "ADMIN_ARTICLE_PUBLISHED" -> "Admin article published". */
export function humanize(code: string): string {
  const words = code.toLowerCase().split('_').filter(Boolean).join(' ');
  return words ? words[0].toUpperCase() + words.slice(1) : code;
}

/** One page that was read: the events before `before`. */
export interface ActivityPart { before: string | null; items: ActivityItem[]; next: string | null }

/**
 * Puts page `n` among the pages that were read. The log grows while it is open,
 * so every page begins where the one before it ends: pages after one that now
 * ends elsewhere are dropped and read again when somebody goes there. Null when
 * page `n` itself no longer follows the one before it.
 */
export function placePart(parts: ActivityPart[], n: number, part: ActivityPart): ActivityPart[] | null {
  if (n > 0 && parts[n - 1]?.next !== part.before) return null;
  return [...parts.slice(0, n), part, ...(parts[n]?.next === part.next ? parts.slice(n + 1) : [])];
}
