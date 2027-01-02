// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { tr } from './i18n/core.ts';
import type {AdminArticle,ArticleContent} from './blogContent';
import {getArticle,saveArticle,transitionArticle,uploadCover} from './blogApi';
import {blogErrorMessage} from './blogErrors';
import {isUnpublished,stepsBeforePublish} from './publishFlow';

/** Saves an article, video or quiz entry: the text when it changed (or is
 *  new), then a newly chosen cover. Returns the saved entry. A cover that
 *  fails to upload keeps the saved text and reports the cover separately.
 *
 *  Saving either one makes the entry a draft on the server. So for an entry
 *  that patients see, or that waits for its time, the cover goes first: it is
 *  what the server may refuse, and then nothing has changed (edge case EC-33:
 *  a refused picture took a live article away from patients). */
export async function persistEntry(id:string,article:AdminArticle|null,content:ArticleContent,changed:boolean,cover:File|null,standaloneQuiz=false):Promise<AdminArticle>{
  let saved=article;
  if(article&&cover&&!isUnpublished(article.status)){
    saved=await uploadCover(id,article.version,cover).catch(e=>coverAfterAll(article,e));
    if(!changed)return saved;
    try{return await saveArticle(id,content,saved.version);}
    // A quiz goes back live only together with its questions (QuizEditor): the
    // server hides questions that are older than the entry's last change.
    catch(e){throw new KeptEntryError(standaloneQuiz?saved:await putBack(saved,article),e);}
  }
  if(!saved||changed)saved=await saveArticle(id,content,saved?.version,standaloneQuiz);
  if(cover){
    try{saved=await uploadCover(id,saved.version,cover);}
    catch(e){throw new CoverError(saved,e);}
  }
  return saved;
}

/** The upload failed, or only its answer got lost: the server knows. */
async function coverAfterAll(before:AdminArticle,cause:unknown):Promise<AdminArticle>{
  const now=await getArticle(before.id).catch(()=>{throw cause;});
  if(now.version===before.version+1&&now.cover_image_id!==before.cover_image_id)return now;
  throw new KeptEntryError(null,cause);
}

/** Live again, or waiting for its time again; as it is when that fails too. */
async function putBack(saved:AdminArticle,before:AdminArticle):Promise<AdminArticle>{
  const when=before.status==='SCHEDULED'&&Date.parse(before.scheduled_for??'')>Date.now()?before.scheduled_for!:undefined;
  try{return await publishEntry(saved,when?'schedule':'publish',when);}catch{return saved;}
}

/** An entry that patients see, or that waits for its time, was not updated.
 *  The words on the screen are not saved and must stay there. `saved` is the
 *  entry with its new cover, or null when nothing has changed at all. */
export class KeptEntryError extends Error{
  constructor(readonly saved:AdminArticle|null,cause:unknown){
    super(tr(!saved?'tpl.imageRefusedNothingChanged':isUnpublished(saved.status)?'tpl.imageSavedTextNotHidden':'tpl.imageSavedTextNot',{error:blogErrorMessage(cause)}));
  }
}

/** Patients saw the entry, and after this failure they do not: say so. */
export function hiddenNow(before:AdminArticle|null,now:AdminArticle,cause:unknown):unknown{
  return before?.status==='PUBLISHED'&&isUnpublished(now.status)?new Error(tr('tpl.hiddenNow',{error:blogErrorMessage(cause)})):cause;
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
  if(!when||Date.parse(when)<=Date.now()){await publishEntry(saved).catch(e=>{throw hiddenNow(before,saved,e);});return false;}
  try{await publishEntry(saved,'schedule',when);}catch(e){throw new PlanLostError(e);}
  return true;
}
