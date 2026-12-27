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
  const [answer,setAnswer]=useState<{id:string;dob:string|null}|null>(null);
  useEffect(()=>{let active=true;load(id).then(r=>{if(active)setAnswer({id,dob:r.date_of_birth??null});}).catch(()=>{/* stays unknown; the page still works */});return()=>{active=false;};},[id,load]);
  return answer?.id===id?answer.dob:undefined;
}
