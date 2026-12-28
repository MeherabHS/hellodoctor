// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
import {useEffect,useState} from 'react';
import {eatDate} from '../ui/afya';
import {ageFrom} from './PatientsDirectory';

/**
 * A Doctor's or Peer Navigator's date of birth with the age, as on the patient
 * record. `undefined` = not known (still loading, or the request failed);
 * `null` = the person never gave one.
 */
export function birthDateText(dob:string|null|undefined,now=Date.now()):string{
  if(dob===undefined)return '—';
  if(!dob)return tr('ui2.notProvided');
  const age=ageFrom(dob,now);
  return `${eatDate(dob)}${age!==null?tr('tpl.ageYears', { age }):''}`;
}

/**
 * The date of birth from a single-person record request (each one is written to
 * the audit log, so never call this for a list). Kept with the person's id, so
 * an answer is never shown for somebody else.
 */
export function useBirthDate(id:string,load:(id:string)=>Promise<{date_of_birth?:string|null}>):string|null|undefined{
  return birthDateIn(usePersonRecord(id,load));
}
export const birthDateIn=(record:{date_of_birth?:string|null}|undefined)=>record&&(record.date_of_birth??null);
/** The whole answer of that request, for a page that shows more of it. */
export function usePersonRecord<T>(id:string,load:(id:string)=>Promise<T>):T|undefined{
  const [answer,setAnswer]=useState<{id:string;record:T}|null>(null);
  useEffect(()=>{let active=true;load(id).then(record=>{if(active)setAnswer({id,record});}).catch(()=>{/* stays unknown; the page still works */});return()=>{active=false;};},[id,load]);
  return answer?.id===id?answer.record:undefined;
}
