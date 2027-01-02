// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Real Agora Web SDK call lifecycle, filling the adapter boundary that
// call-telemetry.ts's own comment names ("no SDK is integrated yet"). Mirrors
// apps/mobile's CallController/AgoraEngineAdapter one-to-one: same backend
// endpoint (`consultations/:id/rtc-token`), same server-assigned channel
// name/uid/token (never derived client-side), same token-renewal-on-expiry
// and connection-state-driven reconnection handling, same CallEvent
// telemetry vocabulary. The Agora SDK itself is dynamically imported only
// when a call actually starts — it touches browser-only APIs
// (getUserMedia/RTCPeerConnection) that must never run during Next.js SSR,
// and it is a large bundle not worth loading for every Doctor Web page.
import type {
  IAgoraRTCClient,
  IAgoraRTCRemoteUser,
  ICameraVideoTrack,
  ILocalVideoTrack,
  IMicrophoneAudioTrack,
} from 'agora-rtc-sdk-ng';
import { api, recordCallTelemetry } from './client';
import { callFailureDiagnostic, describeCallFailure, type CallStage } from './call-failure';
import type { RtcTokenData } from './contracts';
import { validateJoinArgs } from './join-args';
import { AUDIO_ONLY_NOTICE, CAMERA_STILL_UNAVAILABLE, DEVICE_SWITCH_FAILED, openLocalMedia } from './local-media';
import type { DeviceKind, DevicePrefs } from './media-devices';

export type CallPhase = 'connecting' | 'waiting-for-remote' | 'connected' | 'reconnecting' | 'failed' | 'ended';

export interface AgoraCallHandlers {
  onPhaseChange: (phase: CallPhase) => void;
  onRemoteUserChange: (present: boolean) => void;
  onMicStateChange: (enabled: boolean) => void;
  onCameraStateChange: (enabled: boolean) => void;
  onScreenShareChange: (active: boolean) => void;
  onError: (message: string) => void;
  /** Sanitized stage/code line (never tokens or clinical data) for support. */
  onDiagnostic?: (diagnostic: string) => void;
  /** A non-blocking note during the call (for example, audio only); '' clears it. */
  onNotice?: (message: string) => void;
  /** The microphone, camera and speaker in use, after joining or a switch. */
  onDevicesChange?: (inUse: DevicePrefs) => void;
}

/** Microphones, cameras and speakers, without turning any of them on. Until
 *  the browser has been allowed the microphone and camera, names (and on some
 *  browsers ids) are hidden; media-devices.ts names them "Microphone 1" etc. */
export async function listMediaDevices(): Promise<{ microphones: MediaDeviceInfo[]; cameras: MediaDeviceInfo[]; speakers: MediaDeviceInfo[] }> {
  const { default: AgoraRTC } = await import('agora-rtc-sdk-ng');
  const none = (): MediaDeviceInfo[] => [];
  const [microphones, cameras, speakers] = await Promise.all([
    AgoraRTC.getMicrophones(true).catch(none), AgoraRTC.getCameras(true).catch(none), AgoraRTC.getPlaybackDevices(true).catch(none),
  ]);
  return { microphones, cameras, speakers };
}

/** The SDK's join can hang forever when its gateway requests are blocked (CSP,
 * extensions, firewall). Bound it so the user gets an actionable failure and a
 * working Retry instead of an endless "connecting". */
const JOIN_TIMEOUT_MS = 20000;
function withTimeout<T>(promise: Promise<T>, ms: number): Promise<T> {
  let timer: ReturnType<typeof setTimeout>;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(Object.assign(new Error('join timed out'), { code: 'JOIN_TIMEOUT', name: 'JoinTimeout' })), ms);
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

export const CALL_LOST = 'The connection to the call was lost. Check your internet connection, then join again.';

/** One call's full lifecycle for one appointment. Never reused across a
 * different appointment — the owning hook constructs a fresh instance per
 * `appointment.id`, which is what prevents a duplicate/crossed session when
 * the Doctor switches appointments while already on the Telehealth page. */
export class AgoraCallSession {
  private client: IAgoraRTCClient | null = null;
  private micTrack: IMicrophoneAudioTrack | null = null;
  private cameraTrack: ICameraVideoTrack | null = null;
  private screenTrack: ILocalVideoTrack | null = null;
  private screenSharing = false;
  private remoteUser: IAgoraRTCRemoteUser | null = null;
  private localVideoEl: HTMLElement | null = null;
  private remoteVideoEl: HTMLElement | null = null;
  private joining = false;
  private joined = false;
  private destroyed = false;
  private renewing = false;
  /** Server-supplied room-open instant, used only to word a too-early denial. */
  opensAt: string | undefined;
  /** Devices the doctor chose (Meet-style); empty means the browser default. */
  private prefs: DevicePrefs = {};
  private notice = '';

  private readonly appointmentId: string;
  private readonly handlers: AgoraCallHandlers;

  constructor(appointmentId: string, handlers: AgoraCallHandlers) {
    this.appointmentId = appointmentId;
    this.handlers = handlers;
  }

  setDevicePrefs(prefs: DevicePrefs): void { this.prefs = { ...prefs }; }

  private notify(message: string): void { this.notice = message; this.handlers.onNotice?.(message); }

  /** Devices actually in use: ids from the live tracks; the speaker is the chosen one. */
  devicesInUse(): DevicePrefs {
    const id = (track: { getMediaStreamTrack(): MediaStreamTrack } | null) => {
      try { return track?.getMediaStreamTrack().getSettings().deviceId || undefined; } catch { return undefined; }
    };
    return { microphone: id(this.micTrack), camera: id(this.cameraTrack), speaker: this.prefs.speaker };
  }

  /** Switches a device during the call, or remembers it for joining. */
  async chooseDevice(kind: DeviceKind, deviceId: string): Promise<void> {
    this.prefs = { ...this.prefs, [kind]: deviceId || undefined };
    if (!deviceId) return;
    try {
      if (kind === 'microphone') await this.micTrack?.setDevice(deviceId);
      else if (kind === 'camera') {
        if (this.cameraTrack) await this.cameraTrack.setDevice(deviceId);
        else if (this.joined) await this.setCameraEnabled(true);
      } else await this.remoteUser?.audioTrack?.setPlaybackDevice(deviceId);
      if (this.notice === DEVICE_SWITCH_FAILED) this.notify('');
    } catch {
      this.notify(DEVICE_SWITCH_FAILED);
    }
    this.handlers.onDevicesChange?.(this.devicesInUse());
  }

  setLocalVideoElement(el: HTMLElement | null): void {
    this.localVideoEl = el;
    if (el && this.cameraTrack) this.cameraTrack.play(el);
  }
  setRemoteVideoElement(el: HTMLElement | null): void {
    this.remoteVideoEl = el;
    if (el && this.remoteUser?.videoTrack) this.remoteUser.videoTrack.play(el);
  }

  private async mintToken(): Promise<RtcTokenData> {
    return api<RtcTokenData>(`consultations/${this.appointmentId}/rtc-token`, { method: 'POST' });
  }

  async join(): Promise<void> {
    if (this.joining || this.joined || this.destroyed) return;
    this.joining = true;
    let stage: CallStage = 'token';
    try {
      // 1. Server authorization FIRST. If the room is not open (or the
      //    appointment/session is not joinable) the backend refuses here with a
      //    stable code and the Agora SDK is never loaded or initialised.
      const session = await this.mintToken();
      if (this.destroyed) return;
      stage = 'sdk_load';
      const { default: AgoraRTC } = await import('agora-rtc-sdk-ng');
      if (this.destroyed) return;
      // A retry starts from a clean client so handlers are never doubled up.
      if (this.client) {
        try { this.client.removeAllListeners(); await this.client.leave(); } catch { /* best-effort */ }
        this.client = null;
      }
      const client = AgoraRTC.createClient({ mode: 'rtc', codec: 'vp8' });
      this.client = client;
      this.registerClientHandlers(client);
      stage = 'client_join';
      // Pre-flight the four join arguments so a malformed or incomplete token
      // response fails with a precise, sanitized diagnostic (field, type, length —
      // never a value) instead of the SDK's opaque INVALID_PARAMS.
      const args = validateJoinArgs(session);
      if (!args.ok) {
        console.warn('[doctor-web:call]', args.diagnostic);
        throw Object.assign(new Error('invalid join arguments'), { code: `INVALID_${args.field!.toUpperCase()}`, name: 'JoinArguments' });
      }
      await withTimeout(client.join(session.app_id, session.channel_name, session.token, session.uid), JOIN_TIMEOUT_MS);
      if (this.destroyed) { await client.leave().catch(() => undefined); return; }
      stage = 'media_devices';
      // The camera is optional: without one the doctor joins with audio only.
      const { mic, camera } = await openLocalMedia(AgoraRTC, this.prefs);
      if (this.destroyed) { mic.close(); camera?.close(); await client.leave().catch(() => undefined); return; }
      this.micTrack = mic;
      this.cameraTrack = camera;
      if (this.localVideoEl && camera) camera.play(this.localVideoEl);
      stage = 'publish';
      await client.publish(camera ? [mic, camera] : [mic]);
      this.joined = true;
      this.handlers.onMicStateChange(true);
      this.handlers.onCameraStateChange(camera !== null);
      this.notify(camera ? '' : AUDIO_ONLY_NOTICE);
      this.handlers.onDevicesChange?.(this.devicesInUse());
      this.handlers.onPhaseChange(this.remoteUser ? 'connected' : 'waiting-for-remote');
      void recordCallTelemetry(this.appointmentId, 'CALL_INITIATED');
      void recordCallTelemetry(this.appointmentId, 'DOCTOR_JOINED');
    } catch (error) {
      await this.releaseLocalTracks();
      const diagnostic = callFailureDiagnostic(stage, error);
      // Sanitized: stage + short code only. Visible in the console and the UI.
      console.warn('[doctor-web:call]', diagnostic);
      // Also when joining itself worked and the microphone or publishing failed:
      // the doctor would stay in the patient's channel until the next try.
      if (this.client) { try { await this.client.leave(); } catch { /* best-effort */ } }
      if (this.remoteUser) { this.remoteUser = null; this.handlers.onRemoteUserChange(false); }
      this.handlers.onPhaseChange('failed');
      this.handlers.onError(describeCallFailure(stage, error, this.opensAt));
      this.handlers.onDiagnostic?.(diagnostic);
    } finally {
      this.joining = false;
    }
  }

  private registerClientHandlers(client: IAgoraRTCClient): void {
    client.on('connection-state-change', curState => {
      if (this.destroyed) return;
      if (curState === 'RECONNECTING') {
        this.handlers.onPhaseChange('reconnecting');
        void recordCallTelemetry(this.appointmentId, 'DOCTOR_RECONNECTING');
      } else if (curState === 'CONNECTED') {
        if (this.joined) {
          this.handlers.onPhaseChange(this.remoteUser ? 'connected' : 'waiting-for-remote');
          void recordCallTelemetry(this.appointmentId, 'DOCTOR_RECONNECTED');
        }
      } else if (curState === 'DISCONNECTED' && this.joined) {
        // The video service gave up on this connection. Without clearing what
        // belonged to it, join() thought the call was still on and did nothing:
        // "Try joining again" said "Connecting…" for ever, with the camera and
        // microphone still running (edge cases 2027-01-01, EC-17).
        this.joined = false;
        void this.releaseLocalTracks();
        if (this.remoteUser) { this.remoteUser = null; this.handlers.onRemoteUserChange(false); }
        this.handlers.onPhaseChange('failed');
        this.handlers.onError(CALL_LOST);
        void recordCallTelemetry(this.appointmentId, 'DOCTOR_DISCONNECTED');
      }
    });
    client.on('user-published', async (user, mediaType) => {
      if (this.destroyed) return;
      try { await client.subscribe(user, mediaType); } catch { return; }
      this.remoteUser = user;
      if (mediaType === 'video' && user.videoTrack && this.remoteVideoEl) user.videoTrack.play(this.remoteVideoEl);
      if (mediaType === 'audio') {
        user.audioTrack?.play();
        if (this.prefs.speaker) void user.audioTrack?.setPlaybackDevice(this.prefs.speaker).catch(() => undefined);
      }
      this.handlers.onRemoteUserChange(true);
      if (this.joined) this.handlers.onPhaseChange('connected');
    });
    client.on('user-unpublished', (user, mediaType) => {
      if (mediaType === 'video' && this.remoteUser?.uid === user.uid && this.remoteVideoEl) {
        this.remoteVideoEl.replaceChildren();
      }
    });
    client.on('user-left', user => {
      if (this.remoteUser?.uid !== user.uid) return;
      this.remoteUser = null;
      this.handlers.onRemoteUserChange(false);
      if (this.joined) this.handlers.onPhaseChange('waiting-for-remote');
    });
    client.on('token-privilege-will-expire', () => {
      if (this.renewing || this.destroyed) return;
      this.renewing = true;
      this.mintToken()
        .then(fresh => client.renewToken(fresh.token))
        .catch(() => { /* swallowed by design — a genuine failure surfaces honestly through connection-state-change, same as apps/mobile's CallController */ })
        .finally(() => { this.renewing = false; });
    });
  }

  async setMicEnabled(enabled: boolean): Promise<void> {
    if (!this.micTrack) return;
    await this.micTrack.setEnabled(enabled);
    this.handlers.onMicStateChange(enabled);
  }

  async setCameraEnabled(enabled: boolean): Promise<void> {
    if (!this.cameraTrack) {
      // Joined without a camera: turning it on tries again (a webcam plugged
      // in, or allowed in the browser, after joining).
      if (!enabled || !this.client || !this.joined) return;
      try {
        const { default: AgoraRTC } = await import('agora-rtc-sdk-ng');
        const chosen = this.prefs.camera;
        const camera = chosen
          ? await AgoraRTC.createCameraVideoTrack({ cameraId: chosen }).catch(() => AgoraRTC.createCameraVideoTrack())
          : await AgoraRTC.createCameraVideoTrack();
        if (this.destroyed || !this.client) { camera.close(); return; }
        this.cameraTrack = camera;
        if (!this.screenSharing) {
          await this.client.publish(camera);
          if (this.localVideoEl) camera.play(this.localVideoEl);
        }
        this.handlers.onCameraStateChange(true);
        this.notify('');
        this.handlers.onDevicesChange?.(this.devicesInUse());
      } catch {
        this.notify(CAMERA_STILL_UNAVAILABLE);
      }
      return;
    }
    await this.cameraTrack.setEnabled(enabled);
    this.handlers.onCameraStateChange(enabled);
  }

  async toggleScreenShare(): Promise<void> {
    // Screen sharing works with or without a camera.
    if (!this.client) return;
    const { default: AgoraRTC } = await import('agora-rtc-sdk-ng');
    if (this.screenSharing) {
      if (this.screenTrack) {
        await this.client.unpublish(this.screenTrack);
        this.screenTrack.close();
        this.screenTrack = null;
      }
      if (this.cameraTrack) {
        await this.client.publish(this.cameraTrack);
        if (this.localVideoEl) this.cameraTrack.play(this.localVideoEl);
      }
      this.screenSharing = false;
      this.handlers.onScreenShareChange(false);
      return;
    }
    try {
      const track = await AgoraRTC.createScreenVideoTrack({ encoderConfig: '1080p_1' }, 'disable');
      track.on('track-ended', () => { void this.toggleScreenShare(); });
      if (this.cameraTrack) await this.client.unpublish(this.cameraTrack);
      await this.client.publish(track);
      if (this.localVideoEl) track.play(this.localVideoEl);
      this.screenTrack = track;
      this.screenSharing = true;
      this.handlers.onScreenShareChange(true);
    } catch (error) {
      this.handlers.onError(describeCallFailure('publish', error));
    }
  }

  private async releaseLocalTracks(): Promise<void> {
    this.cameraTrack?.close();
    this.micTrack?.close();
    this.screenTrack?.close();
    this.cameraTrack = null;
    this.micTrack = null;
    this.screenTrack = null;
    this.screenSharing = false;
  }

  /** Idempotent: safe to call more than once (unmount + explicit "End Call"
   * both call this), matching apps/mobile's `CallController.leave()`. */
  async leave(): Promise<void> {
    if (this.destroyed) return;
    this.destroyed = true;
    const wasJoined = this.joined;
    this.joined = false;
    const client = this.client;
    if (client) {
      try { await client.unpublish(); } catch { /* best-effort cleanup */ }
    }
    await this.releaseLocalTracks();
    if (client) {
      try { await client.leave(); } catch { /* best-effort cleanup */ }
    }
    if (wasJoined) void recordCallTelemetry(this.appointmentId, 'CALL_ENDED');
    this.handlers.onPhaseChange('ended');
  }
}
