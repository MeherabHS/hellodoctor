import test from 'node:test';
import assert from 'node:assert/strict';
import {buildXlsx,crc32,toCsv,zipStored} from '../src/lib/xlsx.ts';

const decoder = new TextDecoder();

/** Reads a stored ZIP's entries back through its central directory. */
function readZip(zip: Uint8Array): Map<string, string> {
  const view = new DataView(zip.buffer, zip.byteOffset, zip.byteLength);
  const end = zip.length - 22;
  assert.equal(view.getUint32(end, true), 0x06054b50, 'end of central directory');
  const count = view.getUint16(end + 10, true);
  let at = view.getUint32(end + 16, true);
  const files = new Map<string, string>();
  for (let i = 0; i < count; i++) {
    assert.equal(view.getUint32(at, true), 0x02014b50, 'central entry');
    const crc = view.getUint32(at + 16, true);
    const size = view.getUint32(at + 24, true);
    const nameLength = view.getUint16(at + 28, true);
    const local = view.getUint32(at + 42, true);
    const name = decoder.decode(zip.slice(at + 46, at + 46 + nameLength));
    assert.equal(view.getUint32(local, true), 0x04034b50, `local header ${name}`);
    const dataAt = local + 30 + view.getUint16(local + 26, true);
    const data = zip.slice(dataAt, dataAt + size);
    assert.equal(crc32(data), crc, `checksum ${name}`);
    files.set(name, decoder.decode(data));
    at += 46 + nameLength;
  }
  return files;
}

test('crc32 matches the standard check value', () => {
  assert.equal(crc32(new TextEncoder().encode('123456789')), 0xcbf43926);
});

test('a stored zip round-trips its files', () => {
  const files = readZip(zipStored([{ name: 'a.txt', data: new TextEncoder().encode('hello') }, { name: 'dir/b.txt', data: new Uint8Array() }]));
  assert.equal(files.get('a.txt'), 'hello');
  assert.equal(files.get('dir/b.txt'), '');
});

test('the workbook has one sheet per table, numbers as numbers and text that can never run as a formula', () => {
  const files = readZip(buildXlsx([
    { name: 'Selected period', rows: [['Period', 'Peer contacts'], ['Last 30 days', 12]] },
    { name: 'Referrals by Peer Navigator / with [bad] chars and a very long name', rows: [['Peer Navigator'], ['=HYPERLINK("x")'], ['A & B <c>']] },
  ]));
  for (const part of ['[Content_Types].xml', '_rels/.rels', 'xl/workbook.xml', 'xl/_rels/workbook.xml.rels', 'xl/styles.xml', 'xl/worksheets/sheet1.xml', 'xl/worksheets/sheet2.xml']) {
    assert.ok(files.has(part), part);
  }
  const sheet1 = files.get('xl/worksheets/sheet1.xml')!;
  assert.match(sheet1, /<c r="B2"><v>12<\/v><\/c>/, 'a number cell');
  assert.match(sheet1, /<c r="A1" t="inlineStr" s="1">/, 'bold header');
  const sheet2 = files.get('xl/worksheets/sheet2.xml')!;
  assert.match(sheet2, /t="inlineStr"><is><t xml:space="preserve">=HYPERLINK\(&quot;x&quot;\)<\/t>/, 'stored as text');
  assert.ok(!sheet2.includes('<f>'), 'no formula cells at all');
  assert.ok(sheet2.includes('A &amp; B &lt;c&gt;'), 'escaped');
  const workbook = files.get('xl/workbook.xml')!;
  const names = [...workbook.matchAll(/<sheet name="([^"]*)"/g)].map(m => m[1]);
  assert.equal(names[0], 'Selected period');
  assert.ok(names[1].length <= 31 && !/[[\]:*?/\\]/.test(names[1]), names[1]);
});

test('CSV quotes per RFC 4180 and defuses formula injection', () => {
  const csv = toCsv([['Name', 'Note', 'n'], ['Grace, W.', 'said "hi"', 3], ['=cmd()', '@SUM(A1)', null], ['-1', '+2', 4.5]]);
  assert.equal(csv, 'Name,Note,n\r\n"Grace, W.","said ""hi""",3\r\n\'=cmd(),\'@SUM(A1),\r\n\'-1,\'+2,4.5\r\n');
});
