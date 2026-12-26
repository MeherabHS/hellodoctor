// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/**
 * Minimal, dependency-free PDF writer (the sibling of xlsx.ts): text in the
 * two standard Helvetica fonts, lines, filled boxes and one JPEG image.
 * Nothing active is ever written (no JavaScript, links, forms or
 * attachments), and every text goes through `winAnsi` and `pdfString`, so a
 * person's name can never add PDF code. Positions are in points from the
 * page's top left corner; a text's `y` is its baseline.
 */
export type PdfFont = 'regular' | 'bold';
export type PdfColor = readonly [number, number, number];
export interface PdfImage { jpeg: Uint8Array; width: number; height: number }

/** Adobe's widths (1/1000 of the size) for the WinAnsi characters 32 to 255. */
const REGULAR = [
  278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556,
  1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556,
  333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584, 750,
  556, 0, 222, 556, 333, 1000, 556, 556, 333, 1000, 667, 333, 1000, 0, 611, 0, 0, 222, 222, 333, 333, 350, 556, 1000, 333, 1000, 500, 333, 944, 0, 500, 667,
  278, 333, 556, 556, 556, 556, 260, 556, 333, 737, 370, 556, 584, 333, 737, 333, 400, 584, 333, 333, 333, 556, 537, 278, 333, 333, 365, 556, 834, 834, 834, 611,
  667, 667, 667, 667, 667, 667, 1000, 722, 667, 667, 667, 667, 278, 278, 278, 278, 722, 722, 778, 778, 778, 778, 778, 584, 778, 722, 722, 722, 722, 667, 667, 611,
  556, 556, 556, 556, 556, 556, 889, 500, 556, 556, 556, 556, 278, 278, 278, 278, 556, 556, 556, 556, 556, 556, 556, 584, 611, 556, 556, 556, 556, 500, 556, 500,
];
const BOLD = [
  278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611,
  975, 722, 722, 722, 722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 333, 278, 333, 584, 556,
  333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611, 611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584, 750,
  556, 0, 278, 556, 500, 1000, 556, 556, 333, 1000, 667, 333, 1000, 0, 611, 0, 0, 278, 278, 500, 500, 350, 556, 1000, 333, 1000, 556, 333, 944, 0, 500, 667,
  278, 333, 556, 556, 556, 556, 280, 556, 333, 737, 370, 556, 584, 333, 737, 333, 400, 584, 333, 333, 333, 611, 556, 278, 333, 333, 365, 556, 834, 834, 834, 611,
  722, 722, 722, 722, 722, 722, 1000, 722, 667, 667, 667, 667, 278, 278, 278, 278, 722, 722, 778, 778, 778, 778, 778, 584, 778, 722, 722, 722, 722, 667, 667, 611,
  556, 556, 556, 556, 556, 556, 889, 556, 556, 556, 556, 556, 278, 278, 278, 278, 611, 611, 611, 611, 611, 611, 611, 584, 611, 611, 611, 611, 611, 556, 611, 556,
];

/** Unicode characters WinAnsi keeps at 128 to 159. */
const SPECIAL: Record<string, number> = {
  '€': 128, '‚': 130, 'ƒ': 131, '„': 132, '…': 133, '†': 134, '‡': 135, 'ˆ': 136, '‰': 137, 'Š': 138, '‹': 139, 'Œ': 140, 'Ž': 142,
  '‘': 145, '’': 146, '“': 147, '”': 148, '•': 149, '–': 150, '—': 151, '˜': 152, '™': 153, 'š': 154, '›': 155, 'œ': 156, 'ž': 158, 'Ÿ': 159,
};
/** Letters that do not split into a plain letter and an accent. */
const NEAREST: Record<string, string> = {
  'ł': 'l', 'Ł': 'L', 'đ': 'd', 'Đ': 'D', 'ħ': 'h', 'Ħ': 'H', 'ŋ': 'n', 'Ŋ': 'N', 'ı': 'i', 'ə': 'e', 'ɛ': 'e', 'Ɛ': 'E', 'ɔ': 'o', 'Ɔ': 'O',
  'ʼ': "'", 'ʻ': "'", '′': "'", '″': '"', '‐': '-', '‑': '-', '‒': '-', '―': '—', '−': '-', '⁄': '/',
};
/** Invisible characters: bidirectional marks and overrides, zero-width characters, soft hyphen, emoji variation marks. */
const INVISIBLE = /[\u00ad\u061c\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufe00-\ufe0f\ufeff]/g;

/**
 * The text as WinAnsi bytes, one character (32 to 255) per byte. Control
 * characters and line breaks become a space, invisible ones disappear, other
 * alphabets become the nearest plain letter or "?".
 */
export function winAnsi(text: string): string {
  if (/^[ -~]*$/.test(text)) return text;
  let out = '';
  for (const ch of text.replace(INVISIBLE, '').normalize('NFC')) {
    const code = ch.codePointAt(0)!;
    if ((code >= 32 && code < 127) || (code > 160 && code < 256)) out += ch;
    else if (code < 161 || /\s/u.test(ch)) out += ' ';
    else if (SPECIAL[ch]) out += String.fromCharCode(SPECIAL[ch]);
    else if (NEAREST[ch]) out += winAnsi(NEAREST[ch]);
    else {
      // An accent left on its own (no composed letter exists) adds nothing.
      const plain = ch.normalize('NFKD').replace(/\p{M}/gu, '');
      out += /^[ -~]*$/.test(plain) ? plain : '?';
    }
  }
  return out;
}

/** A PDF string literal in plain ASCII: `(`, `)`, `\` and bytes above 126 are escaped. */
export function pdfString(text: string): string {
  return `(${winAnsi(text).replace(/[()\\]/g, '\\$&').replace(/[\x7f-\xff]/g, c => `\\${c.charCodeAt(0).toString(8)}`)})`;
}

/** The width in points of a text already in WinAnsi. */
function bytesWidth(bytes: string, size: number, font: PdfFont): number {
  const widths = font === 'bold' ? BOLD : REGULAR;
  let sum = 0;
  for (let i = 0; i < bytes.length; i++) sum += widths[bytes.charCodeAt(i) - 32] ?? 0;
  return (sum * size) / 1000;
}
export const textWidth = (text: string, size: number, font: PdfFont = 'regular') => bytesWidth(winAnsi(text), size, font);

/**
 * Lines no wider than `width`. Breaks between words; a word that is too long
 * on its own (an email address) breaks after its @, or else after . - _ /. More
 * than `maxLines` lines end in "…". Returns WinAnsi text that `text()` and
 * `textWidth()` leave as it is.
 */
export function wrapText(text: string, width: number, size: number, font: PdfFont = 'regular', maxLines = 60): string[] {
  const fits = (s: string) => bytesWidth(s, size, font) <= width;
  const lines: string[] = [];
  let line = '';
  for (let word of winAnsi(text).split(' ')) {
    if (!word) continue;
    if (line && fits(`${line} ${word}`)) { line += ` ${word}`; continue; }
    if (line) lines.push(line);
    while (!fits(word) && word.length > 1) {
      let end = 1;
      while (end < word.length && fits(word.slice(0, end + 1))) end++;
      const part = word.slice(0, end);
      const soft = part.lastIndexOf('@') + 1 || part.search(/[._/-][^._/-]*$/) + 1;
      if (soft > end / 3) end = soft;
      lines.push(word.slice(0, end));
      word = word.slice(end);
      if (lines.length > maxLines) break;
    }
    line = word;
    if (lines.length > maxLines) break;
  }
  if (line) lines.push(line);
  if (lines.length > maxLines) {
    lines.length = maxLines;
    let last = lines[maxLines - 1];
    while (last && !fits(`${last}\x85`)) last = last.slice(0, -1);
    lines[maxLines - 1] = `${last}\x85`;
  }
  return lines.map(l => l.replace(/[\x80-\x9f]/g, c => UNICODE[c] ?? c));
}
/** WinAnsi 128 to 159 back to Unicode, so a wrapped line can be measured and drawn like any other text. */
const UNICODE: Record<string, string> = Object.fromEntries(Object.entries(SPECIAL).map(([ch, code]) => [String.fromCharCode(code), ch]));

const num = (n: number) => String(Math.round(n * 100) / 100);
const rgb = (c: PdfColor) => c.map(v => num(v / 255)).join(' ');

export class PdfPage {
  private readonly ops: string[] = [];
  private readonly height: number;
  constructor(height: number) { this.height = height; }

  text(x: number, y: number, value: string, options: { size: number; font?: PdfFont; color: PdfColor; align?: 'left' | 'right' }) {
    const { size, font = 'regular', color, align = 'left' } = options;
    const left = align === 'right' ? x - textWidth(value, size, font) : x;
    this.ops.push(`BT /${font === 'bold' ? 'F2' : 'F1'} ${num(size)} Tf ${rgb(color)} rg ${num(left)} ${num(this.height - y)} Td ${pdfString(value)} Tj ET`);
  }
  line(x1: number, y1: number, x2: number, y2: number, color: PdfColor, width = 0.5) {
    this.ops.push(`${rgb(color)} RG ${num(width)} w ${num(x1)} ${num(this.height - y1)} m ${num(x2)} ${num(this.height - y2)} l S`);
  }
  /** A filled box; `y` is its top edge. */
  box(x: number, y: number, width: number, height: number, color: PdfColor) {
    this.ops.push(`${rgb(color)} rg ${num(x)} ${num(this.height - y - height)} ${num(width)} ${num(height)} re f`);
  }
  /** The document's image; `y` is its top edge. */
  image(x: number, y: number, width: number, height: number) {
    this.ops.push(`q ${num(width)} 0 0 ${num(height)} ${num(x)} ${num(this.height - y - height)} cm /Im1 Do Q`);
  }
  content(): string { return this.ops.join('\n'); }
}

/** ASCII text as the bytes of a UTF-16 PDF string, for the document's title. */
const utf16 = (text: string) => `<FEFF${Array.from({ length: text.length }, (_, i) => text.charCodeAt(i).toString(16).padStart(4, '0')).join('').toUpperCase()}>`;

export interface PdfOptions { width: number; height: number; title: string; lang: string; madeAt: Date; image?: PdfImage | null }

export class PdfDocument {
  readonly pages: PdfPage[] = [];
  private readonly options: PdfOptions;
  constructor(options: PdfOptions) { this.options = options; }

  addPage(): PdfPage {
    const page = new PdfPage(this.options.height);
    this.pages.push(page);
    return page;
  }

  build(): Uint8Array<ArrayBuffer> {
    const { width, height, title, lang, madeAt, image } = this.options;
    const encoder = new TextEncoder();
    const chunks: Uint8Array[] = [];
    const offsets: number[] = [];
    let size = 0;
    const write = (data: string | Uint8Array) => {
      const bytes = typeof data === 'string' ? encoder.encode(data) : data;
      chunks.push(bytes);
      size += bytes.length;
    };
    const object = (body: string, stream?: string | Uint8Array) => {
      offsets.push(size);
      write(`${offsets.length} 0 obj\n${body}\n`);
      if (stream !== undefined) { write('stream\n'); write(stream); write('\nendstream\n'); }
      write('endobj\n');
    };
    const font = (name: string) => object(`<< /Type /Font /Subtype /Type1 /BaseFont /${name} /Encoding /WinAnsiEncoding >>`);

    // The comment's bytes above 127 tell transfer programs the file is binary.
    write(new Uint8Array([...encoder.encode('%PDF-1.4\n%'), 0xe2, 0xe3, 0xcf, 0xd3, 0x0a]));
    const first = image ? 7 : 6;
    object(`<< /Type /Catalog /Pages 2 0 R /Lang (${lang === 'sw' ? 'sw-KE' : 'en-KE'}) /ViewerPreferences << /DisplayDocTitle true >> >>`);
    object(`<< /Type /Pages /Count ${this.pages.length} /Kids [${this.pages.map((_, i) => `${first + i * 2} 0 R`).join(' ')}] >>`);
    font('Helvetica');
    font('Helvetica-Bold');
    const date = `D:${madeAt.toISOString().slice(0, 19).replace(/\D/g, '')}Z`;
    object(`<< /Title ${utf16(title)} /Creator (AfyaMkononi Admin) /CreationDate (${date}) >>`);
    if (image) object(`<< /Type /XObject /Subtype /Image /Width ${image.width} /Height ${image.height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${image.jpeg.length} >>`, image.jpeg);
    const resources = `<< /Font << /F1 3 0 R /F2 4 0 R >>${image ? ' /XObject << /Im1 6 0 R >>' : ''} >>`;
    this.pages.forEach((page, i) => {
      const content = page.content();
      object(`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${num(width)} ${num(height)}] /Resources ${resources} /Contents ${first + i * 2 + 1} 0 R >>`);
      // Drawing code is plain ASCII, so its length in characters is its length in bytes.
      object(`<< /Length ${content.length} >>`, content);
    });
    const start = size;
    write(`xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n${offsets.map(o => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}`);
    write(`trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R /Info 5 0 R >>\nstartxref\n${start}\n%%EOF\n`);

    const out = new Uint8Array(size);
    let at = 0;
    for (const chunk of chunks) { out.set(chunk, at); at += chunk.length; }
    return out;
  }
}
