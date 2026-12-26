// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { tr } from './i18n/core.ts';
import type {AdminArticle,ArticleContent} from './blogContent';
import {saveArticle,transitionArticle,uploadCover} from './blogApi';
import {isUnpublished,stepsBeforePublish} from './publishFlow';

/** Saves an article, video or quiz entry: the text when it changed (or is
 *  new), then a newly chosen cover. Returns the saved entry. A cover that
 *  fails to upload keeps the saved text and reports the cover separately. */
export async function persistEntry(id:string,article:AdminArticle|null,content:ArticleContent,changed:boolean,cover:File|null,standaloneQuiz=false):Promise<AdminArticle>{
  let saved=article;
  if(!saved||changed)saved=await saveArticle(id,content,saved?.version,standaloneQuiz);
  if(cover){
    try{saved=await uploadCover(id,saved.version,cover);}
    catch(e){throw new CoverError(saved,e);}
  }
  return saved;
}

export class CoverError extends Error{
  constructor(readonly saved:AdminArticle,readonly cause:unknown){super(tr('lib.coverUploadFailed'));}
}

/** Publishes now, running the backend's remaining internal review steps
 *  first (Admins publish directly; lib/publishFlow). Already published = no-op. */
export async function publishEntry(article:AdminArticle,target:'publish'|'schedule'='publish',when?:string):Promise<AdminArticle>{
  if(article.status==='PUBLISHED'&&target==='publish')return article;
  let updated=article;
  // An entry that waits for its time first leaves that queue.
  if(updated.status==='SCHEDULED')updated=await transitionArticle(updated.id,updated.version,'unpublish');
  for(const step of stepsBeforePublish(updated.status))updated=await transitionArticle(updated.id,updated.version,step);
  return transitionArticle(updated.id,updated.version,target,when);
}

/** The changes are saved, but the entry is a draft now and has lost its time. */
export class PlanLostError extends Error{
  constructor(readonly cause:unknown){super(tr('lib.publishingTimeLost'));}
}

/** Puts a saved entry back where it was: an entry that waited for its time
 *  waits for that same time again (saving a change makes it a draft on the
 *  server), anything else goes live now. Answers whether it is still waiting. */
export async function publishSaved(saved:AdminArticle,before:AdminArticle|null):Promise<boolean>{
  if(saved.status==='SCHEDULED')return true;
  if(!isUnpublished(saved.status))return false;
  const when=before?.status==='SCHEDULED'?before.scheduled_for:null;
  if(!when||Date.parse(when)<=Date.now()){await publishEntry(saved);return false;}
  try{await publishEntry(saved,'schedule',when);}catch(e){throw new PlanLostError(e);}
  return true;
}
