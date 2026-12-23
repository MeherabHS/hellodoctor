// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Choosing the microphone, camera and speaker for a call, like Google Meet
// (product owner, 2026-12-22). Pure helpers, unit-tested; the Agora calls
// live in agora-client.ts.

export type DeviceKind = 'microphone' | 'camera' | 'speaker';
export interface DeviceOption { id: string; label: string }
export interface DevicePrefs { microphone?: string; camera?: string; speaker?: string }
export interface DeviceLists {
  microphones: DeviceOption[];
  cameras: DeviceOption[];
  speakers: DeviceOption[];
  /** The browser hides device names until the microphone and camera are allowed. */
  unlabelled: boolean;
}
type RawDevice = Pick<MediaDeviceInfo, 'deviceId' | 'label'>;

const NAME: Record<DeviceKind, string> = { microphone: 'Microphone', camera: 'Camera', speaker: 'Speaker' };

/** One choice per device, named even when the browser hides names.
 *  Entries without an id (no permission yet on some browsers) are skipped. */
export function deviceOptions(devices: RawDevice[], kind: DeviceKind): DeviceOption[] {
  const seen = new Set<string>();
  const options: DeviceOption[] = [];
  for (const device of devices) {
    if (!device.deviceId || seen.has(device.deviceId)) continue;
    seen.add(device.deviceId);
    options.push({ id: device.deviceId, label: device.label.trim() || `${NAME[kind]} ${options.length + 1}` });
  }
  return options;
}

export function deviceLists(raw: { microphones: RawDevice[]; cameras: RawDevice[]; speakers: RawDevice[] }): DeviceLists {
  return {
    microphones: deviceOptions(raw.microphones, 'microphone'),
    cameras: deviceOptions(raw.cameras, 'camera'),
    speakers: deviceOptions(raw.speakers, 'speaker'),
    unlabelled: [...raw.microphones, ...raw.cameras].some(device => !device.label.trim()),
  };
}

/** What a dropdown shows: the first candidate that is a listed device
 *  (the device in use, then the doctor's choice), else '' (browser default). */
export function shownDevice(options: DeviceOption[], ...candidates: (string | undefined)[]): string {
  for (const id of candidates) if (id && options.some(option => option.id === id)) return id;
  return '';
}

// Choices last while this tab is open. Doctor Web keeps nothing in browser
// storage (scripts/check-source.mjs), so a reload goes back to the defaults.
let remembered: DevicePrefs = {};
export function rememberedDevices(): DevicePrefs { return { ...remembered }; }
export function rememberDevice(kind: DeviceKind, id: string): DevicePrefs {
  remembered = { ...remembered, [kind]: id || undefined };
  return rememberedDevices();
}
