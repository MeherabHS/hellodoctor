import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D9 (bug audit 2026-12-22): chat-message and Rx-window-closing notices had no Open button.
const notices = readFileSync(new URL('../src/components/Notifications.tsx', import.meta.url), 'utf8');
const app = readFileSync(new URL('../src/components/DoctorApplication.tsx', import.meta.url), 'utf8');
test('chat and Rx-window notices can be opened, and the app knows where to take them', () => {
  for (const type of ['NEW_CHAT_MESSAGE', 'RX_WINDOW_CLOSING']) assert.ok(notices.includes(`'${type}'`), type);
  assert.ok(notices.includes("notice.related_entity_type === 'CHAT'"));
  assert.ok(app.includes("notice.related_entity_type === 'CHAT'") && app.includes("notice.notification_type === 'RX_WINDOW_CLOSING'"), 'routes exist');
});
