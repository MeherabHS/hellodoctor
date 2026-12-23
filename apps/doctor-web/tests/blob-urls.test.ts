import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D18 (bug audit 2026-12-22): an image finishing after its component was gone
// created an object URL that nothing would ever release.
test('object URLs are created only while still needed', () => {
  for (const file of ['Articles', 'DoctorApplication']) {
    const source = readFileSync(new URL(`../src/components/${file}.tsx`, import.meta.url), 'utf8');
    assert.ok(source.includes('const blob = await res.blob(); if (cancelled) return;'), file);
    assert.ok(!source.includes('URL.createObjectURL(await res.blob())'), file);
  }
});
