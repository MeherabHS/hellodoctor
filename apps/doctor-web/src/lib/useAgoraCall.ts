// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { useCallback, useEffect, useRef, useState } from 'react';
import { AgoraCallSession, CallPhase, listMediaDevices } from './agora-client';
import { api } from './client';
import { reportCallEnded } from './end-call';
import { deviceLists, rememberDevice, rememberedDevices, type DeviceKind, type DeviceLists, type DevicePrefs } from './media-devices';

export interface AgoraCallState {
  phase: CallPhase | 'idle';
  micEnabled: boolean;
  cameraEnabled: boolean;
  screenSharing: boolean;
  remotePresent: boolean;
  error: string;
  /** Sanitized stage/code line for support; never contains tokens or clinical data. */
  diagnostic: string;
  /** Non-blocking note during the call, e.g. joined with audio only. */
  notice: string;
}

/** One call session per `appointmentId`: switching to a different
 * appointment (or to none) tears down the previous session before anything
 * else happens, so a Doctor can never end up publishing into, or still
 * listening on, the wrong appointment's channel. */
export function useAgoraCall(appointmentId: string | null, opensAt?: string) {
  const [state, setState] = useState<AgoraCallState>({ phase: 'idle', micEnabled: true, cameraEnabled: true, screenSharing: false, remotePresent: false, error: '', diagnostic: '', notice: '' });
  const opensAtRef = useRef<string | undefined>(opensAt);
  opensAtRef.current = opensAt;
  const sessionRef = useRef<AgoraCallSession | null>(null);
  // Meet-style device choice: what the browser offers, what the doctor
  // chose (kept for this tab only) and what the live call is using.
  const [devices, setDevices] = useState<DeviceLists>({ microphones: [], cameras: [], speakers: [], unlabelled: false });
  const [chosen, setChosen] = useState<DevicePrefs>(() => rememberedDevices());
  const [inUse, setInUse] = useState<DevicePrefs>({});
  const localVideoRef = useRef<HTMLDivElement | null>(null);
  const remoteVideoRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    setState({ phase: 'idle', micEnabled: true, cameraEnabled: true, screenSharing: false, remotePresent: false, error: '', diagnostic: '', notice: '' });
    setInUse({});
    return () => { void sessionRef.current?.leave(); sessionRef.current = null; };
  }, [appointmentId]);

  const ensureSession = useCallback((): AgoraCallSession | null => {
    if (!appointmentId) return null;
    if (sessionRef.current) return sessionRef.current;
    const session = new AgoraCallSession(appointmentId, {
      onPhaseChange: phase => setState(previous => ({ ...previous, phase, error: phase === 'failed' ? previous.error : '' })),
      onRemoteUserChange: present => setState(previous => ({ ...previous, remotePresent: present })),
      onMicStateChange: enabled => setState(previous => ({ ...previous, micEnabled: enabled })),
      onCameraStateChange: enabled => setState(previous => ({ ...previous, cameraEnabled: enabled })),
      onScreenShareChange: active => setState(previous => ({ ...previous, screenSharing: active })),
      onError: message => setState(previous => ({ ...previous, error: message })),
      onDiagnostic: diagnostic => setState(previous => ({ ...previous, diagnostic })),
      onNotice: notice => setState(previous => ({ ...previous, notice })),
      onDevicesChange: setInUse,
    });
    sessionRef.current = session;
    if (localVideoRef.current) session.setLocalVideoElement(localVideoRef.current);
    if (remoteVideoRef.current) session.setRemoteVideoElement(remoteVideoRef.current);
    return session;
  }, [appointmentId]);

  const join = useCallback(() => {
    const session = ensureSession();
    if (!session) return;
    session.opensAt = opensAtRef.current;
    session.setDevicePrefs(rememberedDevices());
    setState(previous => ({ ...previous, phase: 'connecting', error: '', diagnostic: '', notice: '' }));
    void session.join();
  }, [ensureSession]);

  const leave = useCallback(() => {
    const session = sessionRef.current;
    sessionRef.current = null;
    // The Doctor ending the call: the empty room is a normal end, not an
    // interrupted call (product owner decision 2026-12-23).
    if (session && appointmentId) {
      void reportCallEnded(appointmentId, path => api(path, { method: 'POST' }));
    }
    void session?.leave();
  }, [appointmentId]);

  const toggleMic = useCallback(() => { void sessionRef.current?.setMicEnabled(!state.micEnabled); }, [state.micEnabled]);
  const toggleCamera = useCallback(() => { void sessionRef.current?.setCameraEnabled(!state.cameraEnabled); }, [state.cameraEnabled]);
  const toggleScreenShare = useCallback(() => { void sessionRef.current?.toggleScreenShare(); }, []);
  const refreshDevices = useCallback(async () => {
    try { setDevices(deviceLists(await listMediaDevices())); } catch { /* keep the last list */ }
  }, []);
  const chooseDevice = useCallback((kind: DeviceKind, id: string) => {
    setChosen(rememberDevice(kind, id));
    void sessionRef.current?.chooseDevice(kind, id);
  }, []);

  const localVideoCallback = useCallback((el: HTMLDivElement | null) => {
    localVideoRef.current = el;
    sessionRef.current?.setLocalVideoElement(el);
  }, []);
  const remoteVideoCallback = useCallback((el: HTMLDivElement | null) => {
    remoteVideoRef.current = el;
    sessionRef.current?.setRemoteVideoElement(el);
  }, []);

  return { state, join, leave, toggleMic, toggleCamera, toggleScreenShare, devices, chosen, inUse, refreshDevices, chooseDevice, localVideoRef: localVideoCallback, remoteVideoRef: remoteVideoCallback };
}
