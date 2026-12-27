// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

type Row = { id: string; queue_actionable?: boolean };

/** The consultation the workspace stays on. The opened one is replaced by
 * itself as the server last sent it (the Prescription button unlocks by that)
 * and kept once it leaves the list. A room opened without choosing holds on to
 * the first live consultation, so the page never moves to another patient, or
 * drops a call, because the list changed. */
export function heldConsultation<T extends Row>(active: T | null, rows: T[], inRoom: boolean, completed: string[]): T | null {
  if (active) return rows.find(row => row.id === active.id) ?? active;
  if (!inRoom) return null;
  return rows.find(row => row.queue_actionable === true && !completed.includes(row.id)) ?? null;
}
