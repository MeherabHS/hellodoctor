import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D8 (bug audit 2026-12-22): at phone width every page's search box was hidden.
const css = readFileSync(new URL('../src/app/web.css', import.meta.url), 'utf8');
test('at phone width only the top bar search is hidden', () => {
  const phone = css.slice(css.indexOf('@media (max-width: 640px)'));
  const block = phone.slice(0, phone.indexOf('\n}') + 2);
  assert.ok(block.includes('.am-topbar .am-search { display: none; }'));
  assert.ok(!/(^|\n)\s*\.am-search \{ display: none; \}/.test(block), 'page searches are not hidden');
});
