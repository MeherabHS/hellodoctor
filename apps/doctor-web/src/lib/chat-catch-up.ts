// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/** Asks the server for the messages after `known`, a page of 50 at a time, or for its newest page
 * when nothing is known yet. `known` is the newest message the server's own list has brought and
 * never one that was sent here: a message that came in just before that one is older, and would
 * never be asked for. Answers what is new and how far the list is known now. */
export async function catchUp<M>(known: M | null, ask: (after: M | null) => Promise<M[]>): Promise<{ messages: M[]; known: M | null }> {
  const messages: M[] = [];
  for (let page = 0; page < 4; page++) {
    const first = known === null, next = await ask(known);
    messages.push(...next);
    known = next.at(-1) ?? known;
    if (first || next.length < 50) break;
  }
  return { messages, known };
}
