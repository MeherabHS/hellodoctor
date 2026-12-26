// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
// Wires the privacy-boundary incident shaper (client-incidents.ts) to a real
// delivery path, mirroring apps/doctor-web/src/lib/client.ts's `reportIncident`
// + `diagnostic` wiring (lines defining `reportIncident`/`diagnostic`).
//
// Doctor Web gates delivery on an in-memory `scope !== null` flag set during
// its own session-restore flow. Admin-web has no equivalent SPA-style restore
// step: src/middleware.ts serves its pages only to a signed-in browser, except
// the ones below. The session cookies are HttpOnly, so the page tells the two
// apart by its own address. The server still decides whether a report counts.
import { createIncidentReporter, IncidentContext } from './client-incidents';
import { signedFetch } from './session-key';

const SIGNED_OUT_PAGES = ['/login', '/invite', '/forgot-password'];
function onSignedInPage(): boolean {
  if (typeof window === 'undefined') return false;
  const path = window.location.pathname;
  return !SIGNED_OUT_PAGES.some((page) => path === page || path.startsWith(`${page}/`));
}

const reportIncident = createIncidentReporter(onSignedInPage, async (body) => {
  const response = await signedFetch('/api/diagnostics', {
    method: 'POST', credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    signal: AbortSignal.timeout(3000), keepalive: true,
  });
  if (!response.ok) throw new Error('Incident delivery failed');
});

/** A request the backend never answered (this portal's proxy said so). */
export function transportFailure(kind: string, route: string) {
  void reportIncident(new Error(kind), { screen: 'Application', operation: 'transport', route }, kind);
}

export function diagnostic(category: string, error?: unknown, context: IncidentContext = {}) {
  void reportIncident(error ?? new Error('Unexpected client exception'),
    { ...context, screen: context.screen ?? 'Application',
      operation: context.operation ?? (category === 'render-error' ? 'render' : category === 'browser-error' ? 'browser_error' : 'unhandled_async') });
}
