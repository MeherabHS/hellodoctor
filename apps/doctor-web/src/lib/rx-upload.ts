// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type { RecordDto, RxPage } from './contracts';

/**
 * Which stored page a failed one is (edge cases 2027-01-01, EC-09): its id, '' when it never arrived,
 * null when nobody can tell. `stored` is what the server has now.
 */
export function arrivedPage(page: RxPage, pages: RxPage[], stored: string[] | undefined): string | null {
  if (!page.storedBefore || !stored) return null;
  const known = new Set([...page.storedBefore, ...pages.map(p => p.documentId)]);
  const extra = stored.filter(id => !known.has(id));
  if (!extra.length) return '';
  return extra.length >= pages.filter(p => p.unsure && p.state !== 'UPLOADED').length ? extra[0] : null;
}

// Upload orchestration only; persistence, page cap, ownership and completion stay server-side.
export async function uploadPrescriptionPages(pages: RxPage[], notes: string, only: string | undefined,
  upload: (page: RxPage, progress: (fraction: number | null) => void) => Promise<RecordDto>, update: (pages: RxPage[]) => void,
  isCurrent: () => boolean, failure: (error: unknown) => string) {
  const current = [...pages];
  for (let index = 0; index < current.length; index++) {
    if (!isCurrent()) throw new DOMException('Session changed', 'AbortError');
    const page = current[index];
    if (page.state === 'UPLOADED' || (only && page.key !== only)) continue;
    current[index] = { ...page, state: 'UPLOADING', error: undefined, uploadProgress: null, uploadNotes: page.uploadNotes ?? notes };
    update([...current]);
    try {
      const result = await upload(current[index], fraction => {
        if (!isCurrent() || current[index].state !== 'UPLOADING') return;
        current[index] = { ...current[index], uploadProgress: fraction === null || !Number.isFinite(fraction) ? null : Math.min(1, Math.max(0, fraction)) };
        update([...current]);
      });
      if (!isCurrent()) throw new DOMException('Session changed', 'AbortError');
      current[index] = { ...current[index], state: 'UPLOADED', uploadProgress: 1, documentId: String(result.id) };
    } catch (error) {
      if (!isCurrent() || (error instanceof DOMException && error.name === 'AbortError')) throw error;
      // Bytes have left, and it was not the server that refused the page.
      const status = (error as { status?: number } | null)?.status ?? 0;
      const unsure = current[index].unsure || status >= 500 || (status < 400 && current[index].uploadProgress != null);
      current[index] = { ...current[index], state: 'FAILED', error: failure(error), unsure };
    }
    update([...current]);
  }
  return current;
}
