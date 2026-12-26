// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

const KEY = 'signOutPending';
function keep(value: boolean) { window.history.replaceState({ ...window.history.state, [KEY]: value }, '', window.location.href); }

/** Signing out while offline: only the server can clear the session cookies, so
 * the wish stays with this tab, also after a reload, and is carried out before
 * the tab restores a session. */
export const pendingSignOut = {
  set() { keep(true); },
  clear() { if (this.is()) keep(false); },
  is(): boolean { return window.history.state?.[KEY] === true; },
};
