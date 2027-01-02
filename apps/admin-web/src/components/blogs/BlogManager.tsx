// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
import {BookIcon} from '@/components/ui/smartIcons';
import {ArticleEditor} from './ArticleEditor';
import {ContentManager} from './ContentManager';

/** Content → Articles: written articles only (videos and quizzes have their own sections). */
export function BlogManager(){
  return <ContentManager kind="article" title={tr('ui.articles')} noun="article" icon={BookIcon} showTopic Editor={ArticleEditor}
    subtitle={tr('ui4.healthArticlesForThePatientApp')}/>;
}
