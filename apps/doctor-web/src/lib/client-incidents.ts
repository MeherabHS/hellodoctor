// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Privacy boundary shared by browser diagnostics and its authenticated BFF.
// Never serialize an Error object, exception prose, request data or full URLs.
export type IncidentContext = { screen?: string; operation?: string; backendReference?: string; route?: string };
const screens = ['Application','Auth','Queue','Chat','SmartRx','Schedule','Qna','Telehealth','Settings','Notifications','Patients'];
const operations = ['render','unhandled_async','browser_error','load','send_message','create_slot','block_slot','cancel_slot','book_appointment','login','verify_login','load_consultation','upload_prescription','complete_consultation','call_telemetry','mint_rtc_token','load_document','update','response_parse'];
const transportTypes = ['GATEWAY_502','GATEWAY_503','GATEWAY_504','CLIENT_TIMEOUT'];
const types = ['Exception','Error','TypeError','SyntaxError','RangeError','ReferenceError','API_FAILURE','RESPONSE_INVALID',...transportTypes];
/** `METHOD /api/v1/...` of a failed call; the backend replaces ids with `:id`. */
export function incidentRoute(path: string, method = 'GET'): string {
  return `${method.toUpperCase()} /api/v1/${path.replace(/^\/api\/proxy\//, '').split('?')[0]}`;
}
export function sanitizedStack(stack: unknown): string {
  if (typeof stack !== 'string') return '';
  return (stack.slice(0,12000).match(/\/_next\/static\/(?:chunks|webpack)\/[a-zA-Z0-9_./%\[\]-]+\.(?:js|tsx?):\d{1,7}:\d{1,7}/g) ?? []).slice(0,24).join('\n').slice(0,6000);
}
export function safeIncident(error: unknown, context: IncidentContext = {}, kind?: string) {
  const name = kind ?? (error instanceof Error ? error.name : 'Exception');
  const error_type = types.includes(name) ? name : 'Exception';
  return {
    client: 'DOCTOR_WEB', error_type, message: `Unexpected client exception (${error_type}).`,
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
export function operationContext(path: string, method = 'GET'): IncidentContext {
  // Never retain IDs/query strings. Only fixed route vocabulary becomes context.
  if (path.includes('/auth/')) return {screen:'Auth',operation:path.endsWith('verify')?'verify_login':'login'};
  if (path.includes('/telemetry')) return {screen:'Telehealth',operation:'call_telemetry'};
  if (path.includes('/rtc-token')) return {screen:'Telehealth',operation:'mint_rtc_token'};
  if (/\/chat\/[^/]+\/messages/.test(path)) return {screen:'Chat',operation:method==='POST'?'send_message':'load'};
  if (path.includes('slots')) return {screen:'Schedule',operation:method==='POST'?'create_slot':method==='PATCH'?'block_slot':method==='DELETE'?'cancel_slot':'load'};
  if (path.includes('/book')) return {screen:'Schedule',operation:'book_appointment'};
  if (path.includes('prescription')) return {screen:'SmartRx',operation:'upload_prescription'};
  if (path.includes('/complete')) return {screen:'SmartRx',operation:'complete_consultation'};
  if (path.includes('document')) return {screen:'SmartRx',operation:'load_document'};
  if (path.includes('qna')) return {screen:'Qna',operation:method==='POST'?'update':'load'};
  if (path.includes('notification')) return {screen:'Notifications',operation:'load'};
  return {screen:'Application',operation:method==='GET'?'load':'update'};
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
      await send(safeIncident(error,context,kind));
      return true;
    } catch { return false; }
    finally { if (ownsSend) sending = false; }
  };
}
