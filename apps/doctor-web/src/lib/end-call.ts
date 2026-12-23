// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/**
 * Tells the server the Doctor ended the call (product owner decision
 * 2026-12-23): the empty room afterwards is a normal end, not an interrupted
 * call that needs review, so the consultation can be completed any time.
 * Best effort: the call ends either way, and the server also accepts it after
 * the provider has reported the leave.
 */
export async function reportCallEnded(
  appointmentId: string,
  post: (path: string) => Promise<unknown>,
): Promise<void> {
  try {
    await post(`consultations/${appointmentId}/end-call`);
  } catch {
    // The call still ends; a dropped report leaves the old grace period.
  }
}
