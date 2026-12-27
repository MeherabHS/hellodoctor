// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect, useRef} from 'react';

/** Gives every cell the name of its column, taken from the table's own header. */
export function labelCells(root: ParentNode) {
  for (const table of root.querySelectorAll('table.admin-table')) {
    const names = [...table.querySelectorAll('thead th')].map(th => th.textContent?.trim() ?? '');
    for (const row of table.querySelectorAll<HTMLTableRowElement>('tbody > tr')) {
      [...row.cells].forEach((cell, i) => {
        const name = cell.colSpan > 1 ? '' : names[i] ?? '';
        if (cell.dataset.label !== name) cell.dataset.label = name;
      });
    }
  }
}

/**
 * On a phone a table row is shown as a card (globals.css, "Phone"), where the
 * header is out of sight: each cell then says itself what it is. One watcher
 * for all tables, so no page has to repeat its column names.
 */
export function TableLabels() {
  const here = useRef<HTMLSpanElement>(null);
  useEffect(() => {
    const page = here.current?.closest('.admin-portal-shell');
    if (!page) return;
    labelCells(page);
    const watcher = new MutationObserver(() => labelCells(page));
    watcher.observe(page, {childList: true, characterData: true, subtree: true});
    return () => watcher.disconnect();
  }, []);
  return <span ref={here} hidden />;
}
