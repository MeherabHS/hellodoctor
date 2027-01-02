// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
import {QuizIcon} from '@/components/ui/smartIcons';
import {ContentManager} from './ContentManager';
import {QuizEditor} from './QuizEditor';

/** Content → Quizzes: multiple-choice quizzes, listed under HIV Prevention &
 *  Sexual Health → Quizzes in the patient app. */
export function QuizManager(){
  return <ContentManager kind="quiz" title={tr('ui.quizzes')} noun="quiz" icon={QuizIcon} Editor={QuizEditor}
    subtitle={tr('ui4.multipleChoiceQuizzesForThePatient')}/>;
}
