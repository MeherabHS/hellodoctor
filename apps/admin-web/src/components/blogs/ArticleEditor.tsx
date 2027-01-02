// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
import {useEffect,useMemo,useRef,useState} from 'react';
import {ArrowLeft,Bold,Heading2,Italic,Link2,List,ListOrdered,Quote} from 'lucide-react';
import type {AdminArticle,ArticleContent,ArticleCategory} from '../../lib/blogContent';
import {articleErrors,blankArticle,editableArticle,nairobiSchedule} from '../../lib/blogContent';
import {getArticle,listCategories,saveCategory,transitionArticle} from '../../lib/blogApi';
import {categoryFor,choiceErrors,choiceFor,OTHER,topicOptions,type TopicChoice} from '../../lib/contentTopics';
import {CoverError,KeptEntryError,PlanLostError,persistEntry,publishEntry,publishSaved} from '../../lib/entryPublish';
import {blogErrorMessage} from '../../lib/blogErrors';
import {useAdminNavigation,useUnsavedChanges} from '../navigation/NavigationGuard';
import {ArticlePreview} from './ArticlePreview';
import {CoverPicker} from './CoverPicker';
import {PublishCard} from './PublishCard';

/** Markdown formatting applied to the current selection of a textarea. */
type Format={label:string;icon:typeof Bold;wrap?:[string,string];prefix?:string;placeholder:string};
const FORMATS:Format[]=[
  {get label(){return tr('ui.bold')},icon:Bold,wrap:['**','**'],get placeholder(){return tr('ui.boldText')}},
  {get label(){return tr('ui.italic')},icon:Italic,wrap:['*','*'],get placeholder(){return tr('ui.italicText')}},
  {get label(){return tr('ui.heading')},icon:Heading2,prefix:'## ',get placeholder(){return tr('ui.heading')}},
  {get label(){return tr('ui.bulletedList')},icon:List,prefix:'- ',get placeholder(){return tr('ui.listItem')}},
  {get label(){return tr('ui.numberedList')},icon:ListOrdered,prefix:'1. ',get placeholder(){return tr('ui.listItem')}},
  {get label(){return tr('ui.quote')},icon:Quote,prefix:'> ',get placeholder(){return tr('ui.quote')}},
  {get label(){return tr('ui.link')},icon:Link2,wrap:['[','](https://)'],get placeholder(){return tr('ui.linkText')}},
];
/** Bold, italic and links wrap the selection. Headings, lists and quotes mark
 *  whole lines from their start: the selected lines, or the cursor's line
 *  (bug audit AW-16: the marker was inserted at the cursor, mid-line). */
export function applyFormat(area:Pick<HTMLTextAreaElement,'value'|'selectionStart'|'selectionEnd'>,format:Format):{value:string;cursor:[number,number]}{
  const {value,selectionStart:s,selectionEnd:e}=area;const selected=value.slice(s,e)||format.placeholder;
  if(format.wrap){const [a,b]=format.wrap;return {value:value.slice(0,s)+a+selected+b+value.slice(e),cursor:[s+a.length,s+a.length+selected.length]};}
  const lineStart=value.lastIndexOf('\n',s-1)+1;const prefix=format.prefix??'';
  const next=value.indexOf('\n',s);const end=s===e?(next===-1?value.length:next):e;
  const block=(value.slice(lineStart,end)||format.placeholder).split('\n').map(l=>prefix+l).join('\n');
  return {value:value.slice(0,lineStart)+block+value.slice(end),cursor:[lineStart,lineStart+block.length]};
}

/** Articles (Blog): a topic first (the six Patient app topics or "Other"),
 *  then a cover, title and Markdown text. Written articles only: videos and
 *  quizzes have their own sections. */
export function ArticleEditor({initial,categories:initialCategories,onSaved,onClose}:{initial:AdminArticle|null;categories:ArticleCategory[];onSaved:()=>void;onClose:(message?:string)=>void}){
  const [categories,setCategories]=useState(initialCategories);
  const [article,setArticle]=useState(initial);
  const [content,setContent]=useState<ArticleContent>(()=>initial?editableArticle(initial):blankArticle());
  const [choice,setChoice]=useState<TopicChoice>(()=>choiceFor(initialCategories.find(c=>c.id===initial?.category_id)));
  const [id]=useState(()=>initial?.id||crypto.randomUUID());
  const [language,setLanguage]=useState<'en'|'sw'>('en');const [previewLanguage,setPreviewLanguage]=useState<'en'|'sw'>('en');
  const [view,setView]=useState<'write'|'preview'>('write');
  const [cover,setCover]=useState<File|null>(null);
  // The preview shows a newly chosen cover before it is saved (bug audit AW-17).
  const coverUrl=useMemo(()=>cover?URL.createObjectURL(cover):'',[cover]);
  useEffect(()=>()=>{if(coverUrl)URL.revokeObjectURL(coverUrl);},[coverUrl]);
  const [busy,setBusy]=useState(false);const [error,setError]=useState('');const [notice,setNotice]=useState('');
  const baseline=useRef(JSON.stringify({content,choice}));
  const bodyRef=useRef<HTMLTextAreaElement>(null);
  const textChanged=JSON.stringify({content,choice})!==baseline.current;
  const dirty=textChanged||Boolean(cover);
  const {requestNavigation}=useAdminNavigation();useUnsavedChanges(dirty,busy);

  function change<K extends keyof ArticleContent>(key:K,value:ArticleContent[K]){setContent(c=>({...c,[key]:value}));setNotice('');}
  function settle(saved:AdminArticle){setArticle(saved);const next=editableArticle(saved);setContent(next);baseline.current=JSON.stringify({content:next,choice});}
  // Everything but the category is checked here; the topic is checked separately.
  const problems=[...choiceErrors(choice),...articleErrors({...content,category_id:content.category_id||'pending'})];
  const archived=article?.status==='ARCHIVED';

  /** Resolves the topic to a category, then saves text and cover. */
  async function persist():Promise<AdminArticle>{
    const resolved=await categoryFor(choice,categories,saveCategory);
    if(resolved.created)setCategories(await listCategories());
    const next={...content,category_id:resolved.id};
    const saved=await persistEntry(id,article,next,textChanged||next.category_id!==article?.category_id,cover);
    setCover(null);settle(saved);return saved;
  }
  async function run(work:()=>Promise<void>,failure=''){
    setBusy(true);setError('');setNotice('');
    try{await work();}
    catch(e){
      if(e instanceof CoverError){settle(e.saved);setError(tr('tpl.textSavedImageNot', { error: blogErrorMessage(e.cause) }));}
      else if(e instanceof KeptEntryError){if(e.saved){setArticle(e.saved);setCover(null);}setError(e.message);}
      else if(e instanceof PlanLostError)setError(`${e.message} ${blogErrorMessage(e.cause)}`);
      else setError(`${failure}${blogErrorMessage(e)}`);
    }finally{setBusy(false);onSaved();}
  }
  const save=()=>run(async()=>{await persist();setNotice(tr('ui.draftSavedPatientsCannotSeeIt'));});
  // Publish returns to the list: nothing is left unsaved, so no prompt.
  const publish=()=>run(async()=>{const waiting=await publishSaved(await persist(),article);onClose(tr(waiting?'tpl.scheduled':'tpl.published', { title: content.title_en.trim() }));},tr('tpl.notPublished'));
  const schedule=(when:string)=>run(async()=>{const at=nairobiSchedule(when);const saved=await persist();await publishEntry(saved,'schedule',at);onClose(tr('tpl.scheduled', { title: saved.title_en }));});
  const action=(name:'unpublish'|'archive')=>run(async()=>{
    if(!article)return;const saved=await transitionArticle(article.id,article.version,name);
    // Unpublishing changes only the status: what is not saved yet stays on the screen.
    if(name==='unpublish'){setArticle(saved);setNotice(tr(dirty?'ui2.unpublishedChangesKept':'ui2.unpublishedItIsADraftAgain'));return;}
    settle(saved);setCover(null);setNotice(tr('ui2.archived'));
  });
  async function reload(){setBusy(true);try{settle(await getArticle(id));setCover(null);setError('');}catch(e){setError(blogErrorMessage(e));}finally{setBusy(false);}}
  function format(f:Format){
    const area=bodyRef.current;if(!area)return;const next=applyFormat(area,f);change(`body_${language}`,next.value);
    requestAnimationFrame(()=>{area.focus();area.setSelectionRange(...next.cursor);});
  }
  const savedCover=article?.cover_image_id?`/api/article-media/${article.id}?v=${article.version}`:'';
  const previewCategory=choice.topic===OTHER?{id:'',name_en:choice.other,name_sw:choice.other,sensitive:true,topic_key:null}:categories.find(c=>c.topic_key===choice.topic);

  return <div className="afya-stack">
    <div className="afya-page-head">
      <div style={{display:'flex',alignItems:'center',gap:12}}>
        <button type="button" className="afya-icon-btn" aria-label={tr('ui.backToArticles')} onClick={()=>requestNavigation(()=>onClose())}><ArrowLeft size={20}/></button>
        <div><h2>{article?tr('ui2.editArticle'):tr('ui2.newArticle')}</h2><p>{dirty?tr('ui2.unsavedChanges'):article?tr('ui2.allChangesSaved'):tr('ui2.notSavedYet')}</p></div>
      </div>
    </div>
    {error&&<div role="alert" className="afya-login-error">{error} {article&&<button type="button" className="afya-btn-secondary" onClick={reload}>{tr('ui.reloadSavedArticle')}</button>}</div>}
    {notice&&<p role="status" className="afya-notice info" style={{margin:0}}>{notice}</p>}

    <div className="afya-two-col">
      <section className="admin-card" style={{padding:0}}>
        <div className="afya-tabs" role="tablist" aria-label={tr('ui.editorView')} style={{padding:'6px 22px 0',marginBottom:0}}>
          <button type="button" role="tab" aria-selected={view==='write'} className={`afya-tab ${view==='write'?'active':''}`} onClick={()=>setView('write')}>{tr('ui.write')}</button>
          <button type="button" role="tab" aria-selected={view==='preview'} className={`afya-tab ${view==='preview'?'active':''}`} onClick={()=>setView('preview')}>{tr('ui.patientPreview')}</button>
        </div>
        {view==='write'?<fieldset disabled={busy||archived} className="afya-form" style={{border:0,margin:0,padding:'18px 22px 22px'}}>
          <label htmlFor="art-topic">{tr('ui.topic')}</label>
          <select id="art-topic" className="afya-select" value={choice.topic} onChange={e=>{setChoice({topic:e.target.value as TopicChoice['topic'],other:choice.other});setNotice('');}}>
            <option value="">{tr('ui.chooseATopic')}</option>
            {topicOptions.map(t=><option key={t.value} value={t.value}>{t.label}</option>)}
          </select>
          {choice.topic===OTHER&&<><label htmlFor="art-topic-other">{tr('ui.topicName')}</label>
            <input id="art-topic-other" value={choice.other} maxLength={80} placeholder={tr('ui.eGMentalHealth')} onChange={e=>setChoice({topic:OTHER,other:e.target.value})}/></>}

          <CoverPicker savedSrc={savedCover} file={cover} onFile={setCover} onError={setError}/>

          <div className="afya-lang-switch" role="group" aria-label={tr('ui.editorLanguage')}>
            <button type="button" aria-pressed={language==='en'} onClick={()=>setLanguage('en')}>{tr('ui.english')}</button>
            <button type="button" aria-pressed={language==='sw'} onClick={()=>setLanguage('sw')}>{tr('ui.kiswahiliOptional')}</button>
          </div>
          <label htmlFor="art-title">{tr('mix.title')}{language==='en'?' *':''}</label>
          <input id="art-title" value={content[`title_${language}`]} maxLength={160} onChange={e=>change(`title_${language}`,e.target.value)}/>
          <label htmlFor="art-body">{tr('mix.article')}{language==='en'?' *':''}</label>
          <div className="afya-md-editor">
            <div className="afya-md-toolbar" role="toolbar" aria-label={tr('ui.formatting')}>{FORMATS.map(f=>{const Icon=f.icon;return <button key={f.label} type="button" className="afya-icon-btn" title={f.label} aria-label={f.label} onClick={()=>format(f)}><Icon size={16}/></button>;})}</div>
            <textarea id="art-body" ref={bodyRef} className="afya-md-body" value={content[`body_${language}`]} maxLength={30000} onChange={e=>change(`body_${language}`,e.target.value)} placeholder={'## Heading\n\nWrite the article…'} rows={16}/>
          </div>
          <p className="afya-stat-note">{language==='sw'?tr('ui2.leaveKiswahiliEmptyAndPatientsSee'):tr('ui2.headingsBoldItalicListsQuotesAnd')}</p>
        </fieldset>:<div style={{padding:'8px 22px 22px'}}><ArticlePreview content={content} category={previewCategory} language={previewLanguage} setLanguage={setPreviewLanguage} article={article} localCover={coverUrl} quiz={null}/></div>}
      </section>

      <PublishCard article={article} noun="article" busy={busy} canSave={dirty||!article} problems={problems} onSave={save} onPublish={publish} onSchedule={schedule} onAction={action}/>
    </div>
  </div>;
}
