import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { openLocalMedia, type LocalMediaSdk } from '../src/lib/local-media.ts';

// Reported 2026-12-22: a doctor without a camera could not consult at all,
// because joining asked for the microphone and camera together and failed.
const mic = { kind: 'mic' } as never;
const camera = { kind: 'camera' } as never;
const fail = (code: string) => Object.assign(new Error(code), { code });

test('with a camera, the doctor joins with both', async () => {
  const sdk: LocalMediaSdk = { createMicrophoneAndCameraTracks: async () => [mic, camera], createMicrophoneAudioTrack: async () => { throw new Error('not needed'); } };
  assert.deepEqual(await openLocalMedia(sdk), { mic, camera });
});

test('without a working camera, the doctor still joins with the microphone', async () => {
  for (const code of ['DEVICE_NOT_FOUND', 'NOT_READABLE', 'PERMISSION_DENIED']) {
    let micAsked = 0;
    const sdk: LocalMediaSdk = { createMicrophoneAndCameraTracks: async () => { throw fail(code); }, createMicrophoneAudioTrack: async () => { micAsked++; return mic; } };
    assert.deepEqual(await openLocalMedia(sdk), { mic, camera: null }, code);
    assert.equal(micAsked, 1);
  }
});

test('without a microphone, joining still fails with the microphone error', async () => {
  const sdk: LocalMediaSdk = { createMicrophoneAndCameraTracks: async () => { throw fail('DEVICE_NOT_FOUND'); }, createMicrophoneAudioTrack: async () => { throw fail('MIC_NOT_FOUND'); } };
  await assert.rejects(openLocalMedia(sdk), /MIC_NOT_FOUND/);
});

test('the call session uses it, publishes only what it has, and shares the screen without a camera', () => {
  const source = readFileSync(new URL('../src/lib/agora-client.ts', import.meta.url), 'utf8');
  assert.ok(source.includes('await openLocalMedia(AgoraRTC, this.prefs)'));
  assert.ok(!source.includes('await AgoraRTC.createMicrophoneAndCameraTracks()'), 'no direct camera-required join');
  assert.ok(source.includes('client.publish(camera ? [mic, camera] : [mic])'));
  assert.ok(!source.includes('if (!this.client || !this.cameraTrack) return;'), 'screen share no longer needs a camera');
});
