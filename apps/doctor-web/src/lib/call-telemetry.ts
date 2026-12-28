// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Adapter boundary for real Agora SDK callbacks. Never infer a joined call from
// opening the Telehealth page or token issuance; no SDK is integrated yet.
export type CallEvent = 'CALL_INITIATED'|'DOCTOR_JOINED'|'DOCTOR_RECONNECTING'|'DOCTOR_RECONNECTED'|'DOCTOR_DISCONNECTED'|'NETWORK_DEGRADED'|'NETWORK_RESTORED'|'CALL_ENDED';
/** Seconds between tries: the server decides from these reports whether the
 * consultation took place and whether the Doctor is in the room. */
const RETRY_AFTER = [2, 5, 15, 30];
const mayWorkLater = (error: unknown) => {
  const status = (error as { status?: unknown } | null)?.status;
  return typeof status === 'number' && (status === 0 || status === 408 || status === 429 || status >= 500);
};
export async function deliverCallTelemetry(appointment: string, event: CallEvent,
  submit: (path:string,body:unknown)=>Promise<unknown>, measurements?:{rtt_ms?:number;packet_loss_percent?:number},
  occurredAt = new Date(), pause = (seconds:number)=>new Promise<unknown>(done=>setTimeout(done,seconds*1000))):Promise<boolean> {
  if (!/^[0-9a-f-]{36}$/i.test(appointment) || !['CALL_INITIATED','DOCTOR_JOINED','DOCTOR_RECONNECTING','DOCTOR_RECONNECTED','DOCTOR_DISCONNECTED','NETWORK_DEGRADED','NETWORK_RESTORED','CALL_ENDED'].includes(event)) return false;
  const {rtt_ms,packet_loss_percent}=measurements??{};
  if ((rtt_ms!==undefined&&(!Number.isInteger(rtt_ms)||rtt_ms<0)) || (packet_loss_percent!==undefined&&(!Number.isFinite(packet_loss_percent)||packet_loss_percent<0||packet_loss_percent>100))) return false;
  for (let tries = 0; ; tries++) {
    try {
      await submit(`consultations/${appointment}/telemetry/events`,{events:[{event_type:event,rtt_ms,packet_loss_percent,occurred_at:occurredAt.toISOString()}]});
      return true;
    } catch (error) {
      if (tries === RETRY_AFTER.length || !mayWorkLater(error)) return false;
    }
    await pause(RETRY_AFTER[tries]);
  }
}
