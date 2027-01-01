import test from 'node:test';
import assert from 'node:assert/strict';
import { encodeWithinRxBudget, RX_PAGE_MAX_BYTES } from '../src/lib/rx-compression.ts';

test('600 KB is a hard byte boundary, not a rounded size or best-effort quality floor', async () => {
  const attempts: number[] = [];
  const blob = await encodeWithinRxBudget(3000, 1500, 'image/jpeg', async (width, height, quality) => {
    assert.equal(width, 2000); assert.equal(height, 1000); attempts.push(quality);
    return new Blob([new Uint8Array(RX_PAGE_MAX_BYTES + (quality === 0.95 ? 1 : 0))], { type: 'image/jpeg' });
  });
  assert.deepEqual(attempts, [0.95, 0.9]); assert.equal(blob.size, RX_PAGE_MAX_BYTES);
});

test('quality exhaustion causes resizing, retaining aspect ratio and retrying quality before returning', async () => {
  const attempts: [number, number, number][] = [];
  const blob = await encodeWithinRxBudget(2000, 1000, 'image/jpeg', async (width, height, quality) => {
    attempts.push([width, height, quality]);
    return new Blob([new Uint8Array(width === 2000 ? RX_PAGE_MAX_BYTES + 1 : RX_PAGE_MAX_BYTES - 1)], { type: 'image/jpeg' });
  });
  assert.equal(attempts[11][2], 0.01); assert.deepEqual(attempts[12], [1000, 500, 0.95]); assert.ok(blob.size <= RX_PAGE_MAX_BYTES);
});

test('a PNG that fits stays a PNG; one that is too big becomes a JPEG in its full size', async () => {
  const attempts: [number, string][] = [];
  const encode = (png: number) => async (width: number, height: number, _quality: number, mime: string) => {
    attempts.push([width, mime]); assert.equal(height, width / 2);
    return new Blob([new Uint8Array(mime === 'image/png' ? png : 5000)], { type: mime });
  };
  assert.equal((await encodeWithinRxBudget(1800, 900, 'image/png', encode(5000))).type, 'image/png');
  assert.equal((await encodeWithinRxBudget(1800, 900, 'image/png', encode(RX_PAGE_MAX_BYTES + 1))).type, 'image/jpeg');
  assert.deepEqual(attempts, [[1800, 'image/png'], [1800, 'image/png'], [1800, 'image/jpeg']]);
});

test('the JPEG made from a PNG is compressed until it fits, like any other', async () => {
  const attempts: [number, string, number][] = [];
  const blob = await encodeWithinRxBudget(1800, 900, 'image/png', async (width, _height, quality, mime) => {
    attempts.push([width, mime, quality]);
    return new Blob([new Uint8Array(RX_PAGE_MAX_BYTES + (mime === 'image/jpeg' && quality <= 0.85 ? 0 : 1))], { type: mime });
  });
  assert.equal(blob.size, RX_PAGE_MAX_BYTES);
  assert.deepEqual(attempts, [[1800, 'image/png', 1], [1800, 'image/jpeg', 0.95], [1800, 'image/jpeg', 0.9], [1800, 'image/jpeg', 0.85]]);
});

test('unusable encoders and oversized decoded images cannot bypass the hard cap', async () => {
  await assert.rejects(encodeWithinRxBudget(8, 8, 'image/jpeg', async () => new Blob([new Uint8Array(RX_PAGE_MAX_BYTES + 1)], { type: 'image/jpeg' })), /600 KB/);
  await assert.rejects(encodeWithinRxBudget(100, 100, 'image/jpeg', async () => new Blob(['invalid'], { type: 'image/png' })), /Unable to compress/);
  await assert.rejects(encodeWithinRxBudget(8193, 100, 'image/jpeg', async () => { throw new Error('must not encode'); }), /too large/);
});

test('session or consultation switch while encoding prevents publishing a photo', async () => {
  let current = true;
  await assert.rejects(encodeWithinRxBudget(100, 100, 'image/jpeg', async () => {
    current = false; return new Blob(['image'], { type: 'image/jpeg' });
  }, () => current), { name: 'AbortError' });
});
