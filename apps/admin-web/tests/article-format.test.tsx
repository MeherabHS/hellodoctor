import test from 'node:test';
import assert from 'node:assert/strict';
import {applyFormat} from '../src/components/blogs/ArticleEditor';

// AW-16 (bug audit 2026-12-22): headings and list markers went in at the
// cursor, mid-line, instead of at the start of the line.
const heading={label:'Heading',icon:(()=>null) as never,prefix:'## ',placeholder:'Heading'};
const bullet={label:'List',icon:(()=>null) as never,prefix:'- ',placeholder:'List item'};
const bold={label:'Bold',icon:(()=>null) as never,wrap:['**','**'] as [string,string],placeholder:'bold'};
const at=(value:string,s:number,e=s)=>({value,selectionStart:s,selectionEnd:e});
test('line markers go at the start of the line, not at the cursor',()=>{
  assert.equal(applyFormat(at('Intro\nTake PrEP daily\nEnd',10),heading).value,'Intro\n## Take PrEP daily\nEnd');
  assert.equal(applyFormat(at('one\ntwo\nthree',1,6),bullet).value,'- one\n- two\nthree');
  assert.equal(applyFormat(at('Intro\n\nEnd',6),bullet).value,'Intro\n- List item\nEnd','empty line gets the placeholder');
  assert.equal(applyFormat(at('Last line',4),heading).value,'## Last line','last line without a newline');
});
test('wrapping formats still wrap the selection',()=>{
  assert.equal(applyFormat(at('take it daily',5,7),bold).value,'take **it** daily');
});
