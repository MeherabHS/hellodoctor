import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D19 (bug audit 2026-12-22): focus left the document viewer about once a minute,
// because the focus effect re-ran whenever the parent passed a new onClose.
const common = readFileSync(new URL('../src/components/Common.tsx', import.meta.url), 'utf8');
test('dialog focus is set once per dialog, not on every parent re-render', () => {
  const hook = common.slice(common.indexOf('function useDialogFocus'), common.indexOf('export function Modal'));
  assert.ok(hook.includes("if (event.key === 'Escape') close.current();"));
  assert.ok(/previous\?\.focus\(\); \};\r?\n {2}\}, \[\]\);/.test(hook), 'focus effect has no dependencies');
});
