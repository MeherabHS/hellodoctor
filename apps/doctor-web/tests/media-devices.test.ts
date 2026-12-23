import test from 'node:test';
import assert from 'node:assert/strict';
import { deviceLists, deviceOptions, rememberDevice, rememberedDevices, shownDevice } from '../src/lib/media-devices.ts';
import { openLocalMedia, type LocalMediaSdk } from '../src/lib/local-media.ts';

// Meet-style microphone, camera and speaker choice (product owner, 2026-12-22).
const dev = (deviceId: string, label = '') => ({ deviceId, label });

test('every device gets a name, even before the browser reveals names', () => {
  assert.deepEqual(deviceOptions([dev('a', 'USB Headset'), dev('b'), dev('a', 'dup'), dev('')], 'microphone'),
    [{ id: 'a', label: 'USB Headset' }, { id: 'b', label: 'Microphone 2' }]);
  const lists = deviceLists({ microphones: [dev('m')], cameras: [dev('c', 'Webcam')], speakers: [] });
  assert.equal(lists.unlabelled, true, 'the panel explains why names are missing');
  assert.deepEqual(lists.cameras, [{ id: 'c', label: 'Webcam' }]);
});

test('a dropdown shows the device in use, then the choice, else the browser default', () => {
  const options = [{ id: 'a', label: 'A' }, { id: 'b', label: 'B' }];
  assert.equal(shownDevice(options, 'b', 'a'), 'b');
  assert.equal(shownDevice(options, undefined, 'a'), 'a');
  assert.equal(shownDevice(options, 'gone', undefined), '', 'an unplugged device falls back to the default');
});

test('choices last for the tab and can be cleared', () => {
  rememberDevice('microphone', 'a');
  assert.equal(rememberedDevices().microphone, 'a');
  rememberDevice('microphone', '');
  assert.equal(rememberedDevices().microphone, undefined);
});

test('joining opens the chosen devices, or the defaults when a chosen one is gone', async () => {
  const mic = { kind: 'mic' } as never, camera = { kind: 'camera' } as never;
  const asked: string[] = [];
  const sdk: LocalMediaSdk = {
    createMicrophoneAndCameraTracks: async (a, v) => {
      asked.push(`${a?.microphoneId ?? 'default'}+${v?.cameraId ?? 'default'}`);
      if (v?.cameraId === 'unplugged') throw Object.assign(new Error('x'), { code: 'DEVICE_NOT_FOUND' });
      return [mic, camera];
    },
    createMicrophoneAudioTrack: async () => mic,
  };
  assert.deepEqual(await openLocalMedia(sdk, { microphone: 'm1', camera: 'c1' }), { mic, camera });
  assert.deepEqual(asked, ['m1+c1']);
  asked.length = 0;
  assert.deepEqual(await openLocalMedia(sdk, { camera: 'unplugged' }), { mic, camera }, 'falls back to the default camera');
  assert.deepEqual(asked, ['default+unplugged', 'default+default']);
});
