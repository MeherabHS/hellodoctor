// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Privacy boundary shared by browser diagnostics and its authenticated BFF.
// Mirrors apps/doctor-web/src/lib/client-incidents.ts exactly, adapted only
// for this app's client identifier and screen/operation vocabulary — both
// client-incidents.ts (client-side) and the backend's client_error_handlers.rs
// (server-side) must agree on these fixed lists, or every admin-web incident
// silently falls back to Application/unhandled_async.
// Never serialize an Error object, exception prose, request data or full URLs.
export type IncidentContext = { screen?: string; operation?: string; backendReference?: string; route?: string };
const screens = ['Application', 'Auth', 'Patients', 'Settings', 'Notifications'];
const operations = ['render', 'unhandled_async', 'browser_error', 'load', 'login', 'verify_login', 'update', 'response_parse', 'transport'];
const transportTypes = ['GATEWAY_502', 'GATEWAY_503', 'GATEWAY_504', 'CLIENT_TIMEOUT'];
const types = ['Exception', 'Error', 'TypeError', 'SyntaxError', 'RangeError', 'ReferenceError', 'API_FAILURE', 'RESPONSE_INVALID', ...transportTypes];
export function sanitizedStack(stack: unknown): string {
  if (typeof stack !== 'string') return '';
  return (stack.slice(0, 12000).match(/\/_next\/static\/(?:chunks|webpack)\/[a-zA-Z0-9_./%\[\]-]+\.(?:js|tsx?):\d{1,7}:\d{1,7}/g) ?? []).slice(0, 24).join('\n').slice(0, 6000);
}
export function safeIncident(error: unknown, context: IncidentContext = {}, kind?: string) {
  const name = kind ?? (error instanceof Error ? error.name : 'Exception');
  const error_type = types.includes(name) ? name : 'Exception';
  return {
    client: 'ADMIN_WEB', error_type, message: `Unexpected client exception (${error_type}).`,
    stack_trace: sanitizedStack(error instanceof Error ? error.stack : ''),
    screen: screens.includes(context.screen ?? '') ? context.screen! : 'Application',
    operation: operations.includes(context.operation ?? '') ? context.operation! : 'unhandled_async',
    platform: 'web', occurred_at: new Date().toISOString(),
    backend_reference: /^[a-f0-9-]{36}$/i.test(context.backendReference ?? '') ? context.backendReference : undefined,
    route: transportTypes.includes(error_type) && typeof context.route === 'string' && context.route.length <= 200 ? context.route : undefined,
  };
}
const backendReference = (context: IncidentContext) => /^[a-f0-9-]{36}$/i.test(context.backendReference ?? '');
/**
 * Whether a failure is worth an incident report from the browser.
 * - Transport failures (the proxy answered because the backend did not, or
 *   the request timed out): yes, throttled per kind and route below. The
 *   backend has no record of them.
 * - API_FAILURE carrying the backend's request id: no. The backend already
 *   recorded that 5xx in full and alerted on it; a second, client-side row
 *   would double-count it. Without a reference it is reported.
 * - Any other error carrying an HTTP status: no. The server answered; an
 *   expected answer (401, 403, 404, 409, 422, 429) is not an exception even
 *   if a caller leaves it unhandled, and a 5xx is the backend's to record.
 * - Aborted or timed-out fetches: no (navigation, ordinary connectivity).
 * - Everything else (render errors, runtime exceptions, unreadable
 *   responses): yes.
 */
export function unexpected(error: unknown, kind?: string, context: IncidentContext = {}): boolean {
  if (kind && transportTypes.includes(kind)) return true;
  if (kind === 'API_FAILURE') return !backendReference(context);
  if (error && typeof error === 'object' && 'status' in error && typeof error.status === 'number') return false;
  return !(error instanceof DOMException && ['AbortError', 'TimeoutError'].includes(error.name));
}
export function createIncidentReporter(authenticated: () => boolean,
  send: (body: ReturnType<typeof safeIncident>) => Promise<unknown>) {
  let sending = false;
  const seen = new WeakSet<object>();
  // One transport report per kind and route a minute: a restart fails every
  // request, and the incident log needs one row with a count, not a flood.
  const lastTransport = new Map<string, number>();
  return async (error: unknown, context: IncidentContext = {}, kind?: string): Promise<boolean> => {
    let ownsSend = false;
    try {
      if (sending || !authenticated() || !unexpected(error, kind, context)) return false;
      if (kind && transportTypes.includes(kind)) {
        const key = `${kind} ${context.route ?? ''}`;
        const now = Date.now();
        if (now - (lastTransport.get(key) ?? 0) < 60_000) return false;
        lastTransport.set(key, now);
      }
      if (error && typeof error === 'object') {
        if (seen.has(error)) return false;
        seen.add(error);
      }
      sending = true; ownsSend = true;
      await send(safeIncident(error, context, kind));
      return true;
    } catch { return false; }
    finally { if (ownsSend) sending = false; }
  };
}
