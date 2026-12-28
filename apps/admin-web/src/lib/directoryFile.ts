// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { tr } from './i18n/core.ts';

/** People one PDF of a directory holds. */
export const FILE_PEOPLE = 5000;
export const LETTERS = [...'ABCDEFGHIJKLMNOPQRSTUVWXYZ'];
/** How many people are listed under each letter, as the server counted them. */
export type LetterCounts = Record<string, number>;
/** First and last letter of the names in a file. */
export type Names = [from: string, to: string];

export const peopleUnder = (counts: LetterCounts, [from, to]: Names = ['A', 'Z']): number =>
  LETTERS.reduce((sum, letter) => sum + (letter >= from && letter <= to ? counts[letter] ?? 0 : 0), 0);

/**
 * The fewest files that hold everybody together, cut between letters and of
 * about the same size. Only a letter that is too long alone stays too long.
 */
export function fileParts(counts: LetterCounts): Names[] {
  const cut = (most: number): Names[] => {
    const parts: Names[] = [];
    let size = 0;
    for (const letter of LETTERS) {
      const people = counts[letter] ?? 0;
      const last = parts.at(-1);
      if (last && size + people <= most) { last[1] = letter; size += people; }
      else { parts.push([letter, letter]); size = people; }
    }
    return parts;
  };
  const files = cut(FILE_PEOPLE).length;
  for (let most = Math.ceil(peopleUnder(counts) / files); most < FILE_PEOPLE; most += 50) {
    const parts = cut(most);
    if (parts.length === files) return parts;
  }
  return cut(FILE_PEOPLE);
}

export const namesText = ([from, to]: Names) => from === to ? from : tr('directoryPdf.fromTo', { from, to });
export const peopleText = (people: number) =>
  people === 1 ? tr('directoryPdf.countOne') : tr('directoryPdf.count', { count: people.toLocaleString('en-KE') });
/** "48 people, names A to F", in the window and in the Activity Log. */
export const fileText = (people: number, names?: Names | null) =>
  names ? tr('directoryPdf.withNames', { people: peopleText(people), names: namesText(names) }) : peopleText(people);
