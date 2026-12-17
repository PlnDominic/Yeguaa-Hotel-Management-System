'use client';
import { useEffect } from 'react';

// On phones, wide data tables turn into stacked cards (one card per row, each value labelled with its column heading).
// The CSS lives in apple.css (table.am-stack, max-width 767px). Tables opt out with data-no-stack.
const MAX_COLUMNS = 12;

const enhance = (root) => {
  root.querySelectorAll('main table:not(.am-stack):not([data-no-stack])').forEach((table) => {
    const headRow = table.tHead?.rows?.[0];
    if (!headRow) return;
    const heads = Array.from(headRow.cells);
    if (heads.length < 3 || heads.length > MAX_COLUMNS) return;
    const labels = heads.map((h) => (h.textContent || '').replace(/\s+/g, ' ').trim());
    table.classList.add('am-stack');
    Array.from(table.tBodies).forEach((body) => {
      Array.from(body.rows).forEach((row) => {
        const cells = Array.from(row.cells);
        if (cells.length !== labels.length) return; // empty-state and total rows keep their own layout
        cells.forEach((cell, i) => { if (labels[i] && cell.getAttribute('data-label') !== labels[i]) cell.setAttribute('data-label', labels[i]); });
      });
    });
  });
};

export default function MobileTables() {
  useEffect(() => {
    if (typeof window === 'undefined' || !window.matchMedia) return undefined;
    const mq = window.matchMedia('(max-width: 767px)');
    let frame = 0;
    const run = () => { frame = 0; if (mq.matches) enhance(document); };
    const schedule = () => { if (!frame) frame = window.requestAnimationFrame(run); };
    const observer = new MutationObserver(schedule);
    observer.observe(document.body, { childList: true, subtree: true });
    mq.addEventListener?.('change', schedule);
    schedule();
    return () => { observer.disconnect(); mq.removeEventListener?.('change', schedule); if (frame) window.cancelAnimationFrame(frame); };
  }, []);
  return null;
}
