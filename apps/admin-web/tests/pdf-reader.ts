import assert from 'node:assert/strict';

/** A small, strict PDF reader for the tests: it trusts nothing but the xref table. */
export interface PdfText { text: string; x: number; y: number; size: number; font: 'regular' | 'bold' }
export interface ReadPdf { raw: string; count: number; object: (n: number) => string; pages: PdfText[][]; contents: string[] }

/** Everything a page's drawing code may use besides numbers, colours and texts. */
const OPERATORS = new Set(['BT', 'ET', 'Tf', 'rg', 'RG', 'Td', 'Tj', 'w', 'm', 'l', 'S', 're', 'f', 'q', 'Q', 'cm', 'Do', '/F1', '/F2', '/Im1']);

/** Reads drawing code the way a viewer does: a text ends at its own unescaped ")", nowhere else. */
function readContent(code: string): PdfText[] {
  const texts: PdfText[] = [];
  let stack: (string | number)[] = [], font: PdfText['font'] = 'regular', size = 0, x = 0, y = 0;
  for (let i = 0; i < code.length;) {
    if (/\s/.test(code[i])) { i++; continue; }
    if (code[i] === '(') {
      let depth = 1, text = '';
      for (i++; depth > 0; i++) {
        assert.ok(i < code.length, 'a text never runs past the page');
        const c = code[i];
        if (c === '\\') {
          const octal = /^[0-7]{1,3}/.exec(code.slice(i + 1, i + 4));
          if (octal) { text += String.fromCharCode(parseInt(octal[0], 8)); i += octal[0].length; }
          else { assert.ok('()\\'.includes(code[i + 1]), `escape \\${code[i + 1]}`); text += code[++i]; }
        } else if (c === '(') { depth++; text += c; } else if (c === ')') { if (--depth) text += c; } else text += c;
      }
      stack.push(new TextDecoder('windows-1252').decode(Uint8Array.from(text, c => c.charCodeAt(0))));
      continue;
    }
    const word = /^[^\s(]+/.exec(code.slice(i, i + 80))![0];
    i += word.length;
    if (/^-?\d+(\.\d+)?$/.test(word)) { stack.push(Number(word)); continue; }
    assert.ok(OPERATORS.has(word), `unexpected drawing code "${word}"`);
    if (word[0] === '/') { stack.push(word); continue; }
    if (word === 'Tf') { font = stack[0] === '/F2' ? 'bold' : 'regular'; size = Number(stack[1]); }
    if (word === 'Td') { x = Number(stack[0]); y = Number(stack[1]); }
    if (word === 'Tj') texts.push({ text: String(stack[0]), x, y, size, font });
    stack = [];
  }
  return texts;
}

export function readPdf(bytes: Uint8Array): ReadPdf {
  // One character per byte, so positions in `raw` are positions in the file.
  const raw = Buffer.from(bytes).toString('latin1');
  assert.ok(raw.startsWith('%PDF-1.4\n%'), 'header');
  assert.ok(raw.endsWith('%%EOF\n'), 'end of file');
  const start = Number(/startxref\n(\d+)\n%%EOF\n$/.exec(raw)![1]);
  assert.equal(raw.slice(start, start + 5), 'xref\n', 'startxref points at the table');
  const size = Number(/^xref\n0 (\d+)\n/.exec(raw.slice(start, start + 30))![1]);
  const table = raw.slice(raw.indexOf('\n', start + 5) + 1, raw.indexOf('trailer', start));
  assert.equal(table.length, size * 20, 'every entry is 20 bytes');
  assert.equal(table.slice(0, 20), '0000000000 65535 f \n');
  const objects: string[] = [''];
  for (let n = 1; n < size; n++) {
    const entry = /^(\d{10}) 00000 n \n$/.exec(table.slice(n * 20, n * 20 + 20));
    assert.ok(entry, `entry ${n}`);
    const at = Number(entry[1]);
    assert.ok(raw.startsWith(`${n} 0 obj\n`, at), `entry ${n} points at its object`);
    objects.push(raw.slice(at, raw.indexOf('\nendobj\n', at)));
  }
  assert.ok(raw.slice(start).includes(`/Size ${size} /Root 1 0 R /Info 5 0 R`), 'trailer');
  const kids = /\/Kids \[([^\]]*)\]/.exec(objects[2])![1].match(/\d+(?= 0 R)/g) ?? [];
  const count = Number(/\/Count (\d+)/.exec(objects[2])![1]);
  assert.equal(kids.length, count, 'page count');
  const contents = kids.map(kid => {
    const page = objects[Number(kid)];
    assert.match(page, /\/Type \/Page /);
    const body = objects[Number(/\/Contents (\d+) 0 R/.exec(page)![1])];
    const [, length] = /<< \/Length (\d+) >>\nstream\n/.exec(body)!;
    const from = body.indexOf('stream\n') + 7;
    assert.equal(body.slice(from + Number(length)), '\nendstream', 'the stream has its stated length');
    return body.slice(from, from + Number(length));
  });
  return { raw, count, object: n => objects[n], contents, pages: contents.map(readContent) };
}

/** Every printed text of the file, joined, as someone reading it would see it. */
export const allText = (pdf: ReadPdf) => pdf.pages.flat().map(t => t.text).join(' ');
