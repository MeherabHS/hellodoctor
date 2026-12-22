import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {SlotMatrix} from '../src/components/operations/SlotMatrix';
import type {AdminSlot} from '../src/lib/api';

// AW-12 (bug audit 2026-12-22): after a date change the doctor dropdown
// showed "All doctors" while the list was still filtered to one doctor.
const slot=(id:string,doctor:string,name:string)=>({id,doctor_id:doctor,doctor_name:name,start_time:'2026-12-23T07:00:00Z',end_time:'2026-12-23T07:10:00Z',status:'AVAILABLE'}) as unknown as AdminSlot;
const day1=[slot('s1','d1','Dr Amani'),slot('s2','d2','Dr Baraka')];
const day2=[slot('s3','d2','Dr Baraka')];
test('the doctor filter stays named after a date change',async()=>{
  const props={date:'2026-12-23',setDate:()=>{},loading:false,error:null,updatedAt:null,busyId:null,onRefresh:()=>{},onToggle:()=>{}};
  let v!:ReactTestRenderer;
  await act(async()=>{v=create(<SlotMatrix {...props} slots={day1}/>);});
  await act(async()=>{v.root.findByType('select').props.onChange({target:{value:'d1'}});});
  await act(async()=>{v.update(<SlotMatrix {...props} date="2026-12-24" slots={day2}/>);});
  const select=v.root.findByType('select');
  assert.equal(select.props.value,'d1','still filtered to Dr Amani');
  const options=select.findAllByType('option').map(o=>o.props.value);
  assert.ok(options.includes('d1'),'and the dropdown can show that name');
  v.unmount();
});
