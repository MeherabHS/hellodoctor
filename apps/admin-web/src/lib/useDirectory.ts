// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect,useRef,useState} from 'react';
import {clearSoftReads,type DirectoryPart,type PartAsked} from './api';

export const DIRECTORY_PAGE=20;
/** People per request while a whole directory is read for its PDF (the server's limit). */
const LARGEST_PART=1000;
/** A search is sent when no letter was typed for this long. */
export const TYPING_PAUSE_MS=250;

/**
 * One page of the patients, doctors or Peer Navigators directory. The server
 * searches, filters and sorts, so the browser never holds the whole list.
 * The last page stays on screen while the next one loads, and an answer that
 * comes too late is dropped. A new `round` reads the page again.
 */
export function useDirectory<Query extends object,Person extends {id:string},Totals>(load:(query:Query&PartAsked)=>Promise<DirectoryPart<Person,Totals>>,query:Query,round=0){
  const asked=JSON.stringify(query);
  const [at,setAt]=useState({asked,offset:0});
  // Another search or filter starts on its first page.
  const offset=at.asked===asked?at.offset:0;
  const [shown,setShown]=useState<{part:DirectoryPart<Person,Totals>;asked:string;offset:number}|null>(null);
  const [failed,setFailed]=useState(false);
  const [attempt,setAttempt]=useState(0);
  const latest=useRef({load,query});
  useEffect(()=>{latest.current={load,query};});
  const before=useRef(asked);
  useEffect(()=>{
    let active=true;
    const read=()=>{
      latest.current.load({...latest.current.query,limit:DIRECTORY_PAGE,offset}).then(part=>{
        if(!active)return;
        setFailed(false);
        // The last people of this page are gone: back to the first page.
        if(offset&&!part.people.length)setAt({asked,offset:0});
        else setShown({part,asked,offset});
      }).catch(()=>{if(active)setFailed(true);});
    };
    const typing=before.current!==asked;before.current=asked;
    if(!typing){read();return()=>{active=false;};}
    const timer=setTimeout(read,TYPING_PAUSE_MS);
    return()=>{active=false;clearTimeout(timer);};
  },[asked,offset,attempt,round]);

  /** Everybody the search and the filters leave, in the page's order. */
  const everyone=async():Promise<Person[]>=>{
    for(let tries=0;tries<3;tries++){
      clearSoftReads();
      const people=new Map<string,Person>();let matching=0,from=0;
      do{
        const part=await load({...query,limit:LARGEST_PART,offset:from});
        matching=part.totals.matching;from+=LARGEST_PART;
        for(const person of part.people)people.set(person.id,person);
      }while(from<matching);
      // Somebody can join, leave or move while the parts are read.
      if(people.size===matching)return [...people.values()];
    }
    throw new Error('The directory changed each time it was read.');
  };
  const retry=()=>setAttempt(n=>n+1);
  return {
    totals:shown?.part.totals??null,people:shown?.part.people??[],offset:shown?.offset??0,failed,
    busy:!failed&&(!shown||shown.asked!==asked||shown.offset!==offset),
    show:(next:number)=>{setAt({asked,offset:next});retry();},retry,everyone,
  };
}
