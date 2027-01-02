// Edge cases 2027-01-01, EC-17: once the connection was lost for good, "Try
// joining again" said "Connecting…" for ever. The session is the real one;
// the video library and the server are stand-ins.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { registerHooks } from 'node:module';
import { fileURLToPath } from 'node:url';

const g = globalThis as Record<string, unknown>;
const stub = (source: string) => ({ url: `data:text/javascript,${encodeURIComponent(source)}`, shortCircuit: true });
registerHooks({
  resolve(spec, context, next) {
    if (spec === 'agora-rtc-sdk-ng') return stub('export default globalThis.testSdk;');
    if (spec === './client') return stub('export const api=async()=>globalThis.testToken;export const recordCallTelemetry=async(_,event)=>{globalThis.testEvents.push(event)};');
    if (spec.startsWith('.') && context.parentURL?.includes('/src/')) {
      const file = new URL(`${spec}.ts`, context.parentURL);
      if (existsSync(fileURLToPath(file))) return next(file.href, context);
    }
    return next(spec, context);
  },
});
g.testToken = { app_id: '0123456789abcdef0123456789abcdef', channel_name: 'room', token: `007${'a'.repeat(120)}`, uid: 1, expires_in: 3600 };
g.testEvents = [];

type Listener = (...values: unknown[]) => unknown;
const clients: FakeClient[] = [];
const closed: string[] = [];
const track = (name: string) => ({
  play() {}, close() { closed.push(name); }, async setEnabled() {}, getMediaStreamTrack: () => ({ getSettings: () => ({ deviceId: name }) }),
});
class FakeClient {
  state = 'DISCONNECTED';
  listeners: Record<string, Listener[]> = {};
  on(name: string, listener: Listener) { (this.listeners[name] ??= []).push(listener); }
  removeAllListeners() { this.listeners = {}; }
  async tell(name: string, ...values: unknown[]) { await Promise.all((this.listeners[name] ?? []).map(l => l(...values))); }
  async go(state: string) { if (this.state !== state) { this.state = state; await this.tell('connection-state-change', state); } }
  async join() { assert.equal(this.state, 'DISCONNECTED'); await this.go('CONNECTED'); }
  async publish() { assert.equal(this.state, 'CONNECTED'); }
  async unpublish() {}
  async subscribe() {}
  async leave() { await this.go('DISCONNECTED'); }
}
g.testSdk = {
  createClient() { const client = new FakeClient(); clients.push(client); return client; },
  createMicrophoneAndCameraTracks: async () => [track('microphone'), track('camera')],
};

const { AgoraCallSession, CALL_LOST } = await import('../src/lib/agora-client.ts');

function room() {
  const seen = { phases: [] as string[], errors: [] as string[], patient: false };
  const session = new AgoraCallSession('a1', {
    onPhaseChange: phase => { seen.phases.push(phase); },
    onRemoteUserChange: present => { seen.patient = present; },
    onMicStateChange() {}, onCameraStateChange() {}, onScreenShareChange() {},
    onError: message => { seen.errors.push(message); },
  });
  return { seen, session };
}
const patient = { uid: 2, audioTrack: { play() {}, async setPlaybackDevice() {} } };

test('after a lost connection the doctor can join again', async () => {
  const { seen, session } = room();
  await session.join();
  const first = clients.at(-1)!;
  await first.tell('user-published', patient, 'audio');
  assert.equal(seen.phases.at(-1), 'connected');

  await first.go('RECONNECTING');
  assert.equal(seen.phases.at(-1), 'reconnecting');
  assert.deepEqual(closed, [], 'a short break keeps the camera and microphone');
  await first.go('DISCONNECTED');
  assert.equal(seen.phases.at(-1), 'failed');
  assert.deepEqual(seen.errors, [CALL_LOST]);
  assert.equal(seen.patient, false);
  assert.deepEqual(closed.sort(), ['camera', 'microphone'], 'nothing keeps listening');

  await session.join();
  const second = clients.at(-1)!;
  assert.notEqual(second, first, 'a new connection');
  assert.equal(seen.phases.at(-1), 'waiting-for-remote');
  await second.tell('user-published', patient, 'audio');
  assert.equal(seen.phases.at(-1), 'connected');
  assert.equal(seen.patient, true);
  const events = g.testEvents as string[];
  assert.equal(events.filter(e => e === 'DOCTOR_JOINED').length, 2);
  assert.equal(events.filter(e => e === 'DOCTOR_DISCONNECTED').length, 1);
});

test('leaving is no lost connection, and a left session stays closed', async () => {
  const { seen, session } = room();
  await session.join();
  const joins = clients.length;
  await session.leave();
  assert.equal(seen.phases.at(-1), 'ended');
  assert.deepEqual(seen.errors, []);
  await session.join();
  assert.equal(clients.length, joins, 'the page makes a new session to rejoin');
  const again = room();
  await again.session.join();
  assert.equal(again.seen.phases.at(-1), 'waiting-for-remote');
});
