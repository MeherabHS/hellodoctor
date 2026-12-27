// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

export interface SlotBatch {
  ranges: Date[][]; keys: string[];
  saved: string[];
  /** Times left alone because the doctor already has a slot there. */
  taken: number;
}

/** Creates the slots of `batch` one by one and continues where it stopped.
 * False when `going` ended it early; other refusals are thrown. */
export async function publishSlots(batch: SlotBatch, create: (from: Date, to: Date, key: string) => Promise<string>,
  isTaken: (error: unknown) => boolean, going: () => boolean, onProgress: () => void): Promise<boolean> {
  for (let i = batch.saved.length + batch.taken; i < batch.ranges.length; i++) {
    if (!going()) return false;
    const [from, to] = batch.ranges[i];
    try { batch.saved.push(await create(from, to, batch.keys[i])); }
    catch (error) { if (!isTaken(error)) throw error; batch.taken++; }
    if (!going()) return false;
    onProgress();
  }
  return true;
}
