// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/** Lists arrive from the server in pages of this many rows. */
export const PAGE_SIZE = 100;

/** Whether "Load more" is offered for a list of `count` rows. `end` is the
 * number of rows at which the server last said there are no more. A refresh
 * makes the list short again, so `end` only speaks for that number. */
export function hasMoreRows(count: number, end: number | null) {
  return count >= PAGE_SIZE && count !== end;
}

/** `next` after `old`. A new row moves the others along, so one can arrive twice. */
export function withNextPage<T extends { id: string }>(old: T[], next: T[]): T[] {
  return [...new Map([...old, ...next].map(row => [row.id, row])).values()];
}
