import React, { useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';

// Row actions: one clear primary button + a "…" menu for the rest. Destructive items go last, in red;
// the caller is expected to confirm them (e.g. with DeleteConfirmationModal).
// The menu is drawn on the page itself (not inside the table), so a scrolling table can never clip it.
export default function RowActions({ primary, items = [] }) {
  const [pos, setPos] = useState(null); // { top, left } while open
  const ref = useRef(null);
  const btn = useRef(null);
  const menu = useRef(null);
  const open = pos !== null;

  const toggle = () => {
    if (open) { setPos(null); return; }
    const r = btn.current.getBoundingClientRect();
    const height = 8 + items.length * 40; // rough height, used only to decide whether to open upwards
    const below = window.innerHeight - r.bottom;
    setPos({ top: below < height + 12 ? Math.max(8, r.top - height - 4) : r.bottom + 4, right: Math.max(8, window.innerWidth - r.right) });
  };

  useEffect(() => {
    if (!open) return undefined;
    const close = (e) => { if (!ref.current?.contains(e.target) && !menu.current?.contains(e.target)) setPos(null); };
    const esc = (e) => { if (e.key === 'Escape') setPos(null); };
    const hide = () => setPos(null);
    document.addEventListener('mousedown', close);
    document.addEventListener('keydown', esc);
    window.addEventListener('resize', hide);
    window.addEventListener('scroll', hide, true); // any scrolling container
    return () => {
      document.removeEventListener('mousedown', close); document.removeEventListener('keydown', esc);
      window.removeEventListener('resize', hide); window.removeEventListener('scroll', hide, true);
    };
  }, [open]);

  return (
    <div className="am-rowactions" ref={ref} onClick={(e) => e.stopPropagation()}>
      {primary && (
        <button type="button" className="am-ra-primary" disabled={primary.disabled} onClick={primary.onClick}>{primary.label}</button>
      )}
      <button type="button" ref={btn} className="am-ra-more" aria-haspopup="menu" aria-expanded={open} aria-label="More actions" onClick={toggle}>
        <i className="fas fa-ellipsis-h" aria-hidden="true"></i>
      </button>
      {open && createPortal(
        <div className="am-ra-menu" role="menu" ref={menu} style={{ position: 'fixed', top: pos.top, right: pos.right, left: 'auto', zIndex: 1000 }} onClick={(e) => e.stopPropagation()}>
          {items.map((it) => (
            <button key={it.label} type="button" role="menuitem" className={it.danger ? 'danger' : ''} disabled={it.disabled}
              onClick={() => { setPos(null); it.onClick(); }}>
              {it.icon && <i className={`fas ${it.icon}`} aria-hidden="true"></i>}{it.label}
            </button>
          ))}
        </div>,
        document.body
      )}
    </div>
  );
}
