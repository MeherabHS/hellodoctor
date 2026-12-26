import test from 'node:test';
import assert from 'node:assert/strict';
import { PdfDocument, pdfString, textWidth, winAnsi, wrapText } from '../src/lib/pdf.ts';
import { allText, readPdf } from './pdf-reader.ts';

const INK = [0, 0, 0] as const;
const make = (texts: string[], image?: { jpeg: Uint8Array; width: number; height: number }) => {
  const pdf = new PdfDocument({ width: 842, height: 595, title: 'Orodha (ya) é', lang: 'en', madeAt: new Date('2026-12-26T11:05:00Z'), image });
  texts.forEach(t => pdf.addPage().text(30, 40, t, { size: 9, color: INK }));
  return pdf.build();
};

test('the file is a valid PDF: xref offsets, page count, stream lengths and trailer', () => {
  const pdf = readPdf(make(['one', 'two é', 'three']));
  assert.equal(pdf.count, 3);
  assert.deepEqual(pdf.pages.map(p => p[0].text), ['one', 'two é', 'three']);
  assert.equal(pdf.pages[0][0].y, 555, 'positions count from the top of the page');
  assert.match(pdf.object(1), /\/Type \/Catalog/);
  assert.match(pdf.object(5), /\/CreationDate \(D:20261226110500Z\)/);
  assert.ok(pdf.object(3).includes('/BaseFont /Helvetica ') && pdf.object(4).includes('/BaseFont /Helvetica-Bold '));
});

test('a JPEG is stored byte for byte and the offsets after it still hold', () => {
  // Bytes above 127, line ends and PDF words inside the picture must not matter.
  const jpeg = new Uint8Array([0xff, 0xd8, 0x0a, 0x0d, 0x80, 0xff, ...new TextEncoder().encode('endstream endobj xref'), 0xff, 0xd9]);
  const bytes = make(['after the picture'], { jpeg, width: 7, height: 5 });
  const pdf = readPdf(bytes);
  assert.match(pdf.object(6), /\/Width 7 \/Height 5 .*\/Filter \/DCTDecode/);
  assert.ok(Buffer.from(bytes).includes(Buffer.from(jpeg)));
  assert.equal(allText(pdf), 'after the picture');
});

test('no text can add PDF code', () => {
  for (const name of ['(', ')', '\\', '\\)', ') Tj ET /JavaScript (', 'a\\', '))((\\\\', 'x) Tj ET Q\nendstream endobj', '\\051', '\r\n\t) Tj']) {
    const pdf = readPdf(make([name])); // throws on any drawing code that is not ours
    assert.equal(pdf.pages[0].length, 1, name);
    assert.equal(pdf.pages[0][0].text, name.replace(/[\r\n\t]/g, ' '));
  }
  assert.equal(pdfString('a(b)c\\d'), '(a\\(b\\)c\\\\d)');
  for (const active of ['/JavaScript', '/JS', '/URI', '/Annots', '/EmbeddedFile', '/OpenAction', '/AcroForm', '/Launch']) {
    assert.ok(!readPdf(make(['plain'])).raw.includes(active), active);
  }
});

test('names keep their letters; other alphabets fall back; hidden characters go', () => {
  const read = (name: string) => readPdf(make([name])).pages[0][0].text;
  assert.equal(read("Ng'ang'a"), "Ng'ang'a");
  assert.equal(read('Ng’ang’a “Jr” – 5 € …'), 'Ng’ang’a “Jr” – 5 € …');
  assert.equal(read('José Müller Çelik ñ ß Ø'), 'José Müller Çelik ñ ß Ø');
  assert.equal(read('Jose\u0301'), 'José', 'a separate accent is joined to its letter');
  assert.equal(read('Mũthoni Kĩarie Łukasz Đorđe Dvořák Ş'), 'Muthoni Kiarie Lukasz Dorde Dvorák S');
  assert.equal(read('Amina 😀 王'), 'Amina ? ?');
  assert.equal(read('Amina \u202Egnp.exe\u202C\u200B\u2066x\u2069\uFEFF'), 'Amina gnp.exex', 'no right-to-left override, no zero-width characters');
  assert.equal(read('a\u0000b\u0007c\u009Fd\u00A0e\u2003f\u2028g'), 'a b c d e f g');
  assert.equal(winAnsi('ﬁle ½'), 'file ½');
});

test('widths are the real Helvetica widths', () => {
  assert.equal(textWidth('Hello', 1000), 722 + 556 + 222 + 222 + 556);
  assert.equal(textWidth('Hello', 1000, 'bold'), 722 + 556 + 278 + 278 + 611);
  assert.equal(textWidth('—é’', 1000), 1000 + 556 + 222);
});

test('wrapping keeps every word and never passes the width', () => {
  const text = 'Jaramogi Oginga Odinga Teaching and Referral Hospital – Kisumu’s “main” branch';
  const lines = wrapText(text, 100, 9);
  assert.ok(lines.length > 2);
  assert.equal(lines.join(' '), text);
  for (const line of lines) assert.ok(textWidth(line, 9) <= 100, line);
  assert.deepEqual(wrapText('halima.nganga2@example.test', 90, 9), ['halima.nganga2@', 'example.test'], 'an email address breaks after its @');
  const long = wrapText('x'.repeat(200), 50, 9);
  assert.equal(long.join(''), 'x'.repeat(200));
  assert.ok(long.every(l => textWidth(l, 9) <= 50));
  assert.deepEqual(wrapText('', 50, 9), []);
  const cut = wrapText('word '.repeat(300), 60, 9, 'regular', 3);
  assert.equal(cut.length, 3);
  assert.ok(cut[2].endsWith('…') && textWidth(cut[2], 9) <= 60);
});
