// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type { AppErrorLogItem } from '../data/adminStore';
import { getSystemErrors, type DirectoryPart, type PartAsked } from './api';
import { backendSystemErrorToStoreItem } from './useBackendSync';

/** 'ALL' where nothing is chosen. */
export interface IncidentQuery { search: string; severity: string; subsystem: string; status: string }
const SERVER_STATUS: Record<string, string> = { UNRESOLVED: 'OPEN', INVESTIGATING: 'ACKNOWLEDGED', RESOLVED: 'RESOLVED' };
const chosen = (value: string) => (value === 'ALL' ? undefined : value);

/** One page of the incidents. The server searches and filters all of them. */
export async function getIncidentPage(q: IncidentQuery & PartAsked): Promise<DirectoryPart<AppErrorLogItem, object>> {
  const feed = await getSystemErrors({
    search: q.search.trim() || undefined, severity: chosen(q.severity), subsystem: chosen(q.subsystem), status: SERVER_STATUS[q.status],
    page: q.offset / q.limit + 1, page_size: q.limit,
  });
  return { totals: { matching: feed.total }, people: feed.items.map(log => backendSystemErrorToStoreItem(log, feed.impacted_accounts)) };
}
