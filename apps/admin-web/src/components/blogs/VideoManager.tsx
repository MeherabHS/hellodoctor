// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
import {VideoIcon} from '@/components/ui/smartIcons';
import {ContentManager} from './ContentManager';
import {VideoEditor} from './VideoEditor';

/** Content → Videos: YouTube videos shown under Videos in the patient app. */
export function VideoManager(){
  return <ContentManager kind="video" title={tr('ui.videos')} noun="video" icon={VideoIcon} Editor={VideoEditor}
    subtitle={tr('ui4.youtubeVideosForThePatientApp')}/>;
}
