// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type {KeyboardEvent} from 'react';

/** For `onKeyDown` of an open window: Tab goes round inside it and never
 * reaches the buttons of the page behind. */
export function tabInside(e:KeyboardEvent<HTMLElement>){
  if(e.key!=='Tab')return;
  const stops=[...e.currentTarget.querySelectorAll<HTMLInputElement>('button:not(:disabled),input:not(:disabled),select:not(:disabled),textarea:not(:disabled)')]
    // Tab stops only once in a group of round buttons: at the chosen one.
    .filter((stop,_,all)=>stop.type!=='radio'||stop.checked||!all.some(other=>other.name===stop.name&&other.checked));
  const at=stops.indexOf(document.activeElement as HTMLInputElement);
  if(at>0&&at<stops.length-1)return;
  const next=e.shiftKey?(at===0||at<0?stops.length-1:at-1):(at===stops.length-1?0:at+1);
  e.preventDefault();stops[next]?.focus();
}
