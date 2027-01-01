import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// EC-34 (edge cases 2027-01-01): a half-written article was lost without a question when the
// doctor clicked a menu, went Back, started a visit or used the top search box. It is now kept
// while the doctor is elsewhere; what cannot be kept (refresh, closing, signing out) asks first.
const read = (name: string) => readFileSync(new URL(`../src/components/${name}.tsx`, import.meta.url), 'utf8');
const app = read('DoctorApplication'), articles = read('Articles');

test('an unfinished article stays mounted on every other page, outside the page that is replaced', () => {
  assert.match(app, /\(page === 'articles' \|\| unsavedArticle\) && <div key="articles"[^\n]*display: 'none'[^\n]*<Articles [^\n]*onUnsaved=\{setUnsavedArticle\}/);
  assert.match(app, /page !== 'articles' && <div key=\{`\$\{page\}-\$\{revision\}`\}/);
  assert.equal(app.split('<Articles ').length, 2, 'there is one article screen, not a second empty one');
});

test('unsaved means typed since the last save, or still being saved or published', () => {
  assert.match(articles, /const unsaved = editing && \(busy \|\| typed\(\) !== stored\.current\);/);
  assert.match(articles, /\(\) => onUnsaved\?\.\(false\)/, 'nothing is left to ask about after signing out');
});

test('refreshing, closing and signing out ask first, and only when something is unsaved', () => {
  assert.match(app, /if \(!unsavedArticle\) return;[\s\S]{0,200}addEventListener\('beforeunload', ask\)/);
  assert.match(app, /async function logout\(\) \{ if \(unsavedArticle && !window\.confirm\(/);
});

test('archiving says that unsaved words are lost, and then shows the archived text', () => {
  assert.match(articles, /unsaved \? ' What you typed since the last save will be lost\.' : ''/);
  assert.match(articles, /open\(a\); setNotice\('Article archived\.'\)/);
});
