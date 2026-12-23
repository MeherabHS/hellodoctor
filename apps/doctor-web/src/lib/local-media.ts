// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type { ICameraVideoTrack, IMicrophoneAudioTrack } from 'agora-rtc-sdk-ng';
import type { DevicePrefs } from './media-devices';

type MicConfig = { microphoneId?: string } | undefined;
type CameraConfig = { cameraId?: string } | undefined;

/** The two Agora SDK calls this needs (the real SDK, or a fake in tests). */
export interface LocalMediaSdk {
  createMicrophoneAndCameraTracks(audio?: MicConfig, video?: CameraConfig): Promise<[IMicrophoneAudioTrack, ICameraVideoTrack]>;
  createMicrophoneAudioTrack(audio?: MicConfig): Promise<IMicrophoneAudioTrack>;
}

export interface LocalMedia {
  mic: IMicrophoneAudioTrack;
  /** Null when no camera could be started: the doctor consults by voice. */
  camera: ICameraVideoTrack | null;
}

export const AUDIO_ONLY_NOTICE = 'No camera available: you joined with audio only. The patient can hear you. Turn the camera on to try again.';
export const CAMERA_STILL_UNAVAILABLE = 'The camera still could not be started. Check it is connected, allowed in the browser and not used by another app. You can carry on with audio.';
export const DEVICE_SWITCH_FAILED = 'That device could not be used. Check it is connected and not used by another app.';

/** The microphone is required; the camera is not (product owner 2026-12-22:
 *  no camera meant no consultation at all). In order:
 *  1. the chosen microphone and camera together (one browser prompt);
 *  2. the browser's default devices, in case a chosen one was unplugged;
 *  3. the microphone alone (chosen, then default): audio only.
 *  If no microphone can be opened, that error is thrown and the join fails. */
export async function openLocalMedia(sdk: LocalMediaSdk, prefs: Pick<DevicePrefs, 'microphone' | 'camera'> = {}): Promise<LocalMedia> {
  const mic: MicConfig = prefs.microphone ? { microphoneId: prefs.microphone } : undefined;
  const cam: CameraConfig = prefs.camera ? { cameraId: prefs.camera } : undefined;
  try {
    const [m, c] = await sdk.createMicrophoneAndCameraTracks(mic, cam);
    return { mic: m, camera: c };
  } catch { /* try the defaults, then audio only */ }
  if (mic || cam) {
    try {
      const [m, c] = await sdk.createMicrophoneAndCameraTracks();
      return { mic: m, camera: c };
    } catch { /* audio only */ }
  }
  try {
    return { mic: await sdk.createMicrophoneAudioTrack(mic), camera: null };
  } catch (error) {
    if (!mic) throw error;
    return { mic: await sdk.createMicrophoneAudioTrack(), camera: null };
  }
}
