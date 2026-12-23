// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type { CampaignContent } from './api';
import { tr } from './i18n/core.ts';

// Mirrors the backend's own limits exactly
// (`services/backend/src/api/v1/campaign_handlers.rs::CampaignContent::validate`)
// so the Admin sees a client-side error before ever submitting, not only
// after a 422 round trip.
export const CAMPAIGN_TITLE_MAX = 160;
export const CAMPAIGN_BODY_MAX = 600;

export function campaignFieldErrors(content: CampaignContent): string[] {
  const errors: string[] = [];
  for (const [label, value, max] of [
    [tr('lib.englishTitle'), content.title_en, CAMPAIGN_TITLE_MAX],
    [tr('lib.kiswahiliTitle'), content.title_sw, CAMPAIGN_TITLE_MAX],
    [tr('lib.englishMessage'), content.body_en, CAMPAIGN_BODY_MAX],
    [tr('lib.kiswahiliMessage'), content.body_sw, CAMPAIGN_BODY_MAX],
  ] as const) {
    const trimmed = value.trim();
    if (!trimmed) errors.push(tr('lib.fieldRequired', { label }));
    else if (trimmed.length > max) errors.push(tr('lib.fieldTooLong', { label, max }));
  }
  return errors;
}

/** Whether the form differs from the saved campaign. Publishing or
 *  scheduling saves such edits first, so the audience gets exactly the text
 *  the Admin sees (bug audit AW-1: unsaved edits used to be dropped). */
export function hasUnsavedEdits(saved: CampaignContent, form: CampaignContent): boolean {
  return (
    saved.title_en !== form.title_en ||
    saved.title_sw !== form.title_sw ||
    saved.body_en !== form.body_en ||
    saved.body_sw !== form.body_sw ||
    saved.audience !== form.audience
  );
}
