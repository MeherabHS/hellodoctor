import test from 'node:test';
import assert from 'node:assert/strict';
import {fileParts,fileText,peopleUnder,type LetterCounts} from '../src/lib/directoryFile.ts';

const counts=(numbers:number[]):LetterCounts=>Object.fromEntries(numbers.map((n,i)=>[String.fromCharCode(65+i),n]));

test('a directory is cut between letters into the fewest files, of about the same size',()=>{
  const many=counts([612,241,318,287,402,356,214,268,190,407,381,246,604,289,188,247,9,236,398,97,52,64,83,2,18,5]);
  assert.equal(peopleUnder(many),6214);
  assert.deepEqual(fileParts(many),[['A','J'],['K','Z']]);
  assert.deepEqual(fileParts(many).map(p=>peopleUnder(many,p)),[3295,2919]);
  assert.deepEqual(fileParts(counts([10,20])),[['A','Z']]);
  assert.deepEqual(fileParts({}),[['A','Z']]);
});

test('every letter is in one file, and only a letter that is too long alone is over the limit',()=>{
  const lists=[counts(Array(26).fill(5000)),counts(Array(26).fill(2501)),counts([1,9000,1]),counts(Array.from({length:26},(_,i)=>(i*7919)%4001)),{B:3000,M:2500,Z:5001}];
  for(const list of lists){
    const parts=fileParts(list);
    assert.equal(parts[0][0],'A');assert.equal(parts.at(-1)![1],'Z');
    parts.slice(1).forEach(([from],i)=>assert.equal(from.charCodeAt(0),parts[i][1].charCodeAt(0)+1));
    assert.equal(parts.reduce((sum,p)=>sum+peopleUnder(list,p),0),peopleUnder(list));
    for(const part of parts)assert.ok(part[0]===part[1]||peopleUnder(list,part)<=5000,part.join());
  }
  assert.deepEqual(fileParts(lists.at(-1)!).map(p=>p.join('')),['AL','MY','ZZ']);
});

test('what a file holds, in words',()=>{
  assert.equal(fileText(1234),'1,234 people');
  assert.equal(fileText(1,['M','M']),'1 person, names M');
  assert.equal(fileText(48,['A','F']),'48 people, names A to F');
});
