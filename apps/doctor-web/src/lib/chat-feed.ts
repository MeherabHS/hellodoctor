// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/** Where a chat stood before its list changed. */
export type FeedPlace = { top: number; height: number; first?: string; last?: string; atEnd: boolean };

/** Close enough to the bottom to count as reading the newest message. */
export const atFeedEnd = (feed: { scrollTop: number; scrollHeight: number; clientHeight: number }) => feed.scrollHeight - feed.scrollTop - feed.clientHeight < 80;

/** How far a chat is scrolled after its list changed (edge cases 2027-01-01,
 * EC-44). It opens on the newest message, follows new ones while that is where
 * the doctor reads, and always shows what they wrote. Whoever reads further up
 * keeps their place: new ones go below, older ones above. */
export function feedTop(before: FeedPlace | null, now: { height: number; first?: string; last?: string; ownLast: boolean }): number {
  if (!before || before.atEnd || (now.ownLast && now.last !== before.last)) return now.height;
  return now.first !== before.first ? before.top + now.height - before.height : before.top;
}
