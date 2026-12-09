import React, { useEffect, useRef, useState } from 'react';

// Row actions: one clear primary button + a "…" menu for the rest. Destructive items go last, in red;
// the caller is expected to confirm them (e.g. with DeleteConfirmationModal).
export default function RowActions({ primary, items = [] }) {
  const [open, setOpen] = useState(false);
  const ref = useRef(null);
  useEffect(() => {
    if (!open) return undefined;
    const close = (e) => { if (ref.current && !ref.current.contains(e.target)) setOpen(false); };
    const esc = (e) => { if (e.key === 'Escape') setOpen(false); };
    document.addEventListener('mousedown', close);
    document.addEventListener('keydown', esc);
    return () => { document.removeEventListener('mousedown', close); document.removeEventListener('keydown', esc); };
  }, [open]);

  return (
    <div className="am-rowactions" ref={ref} onClick={(e) => e.stopPropagation()}>
      {primary && (
        <button type="button" className="am-ra-primary" disabled={primary.disabled} onClick={primary.onClick}>{primary.label}</button>
      )}
      <button type="button" className="am-ra-more" aria-haspopup="menu" aria-expanded={open} aria-label="More actions" onClick={() => setOpen(!open)}>
        <i className="fas fa-ellipsis-h" aria-hidden="true"></i>
      </button>
      {open && (
        <div className="am-ra-menu" role="menu">
          {items.map((it) => (
            <button key={it.label} type="button" role="menuitem" className={it.danger ? 'danger' : ''} disabled={it.disabled}
              onClick={() => { setOpen(false); it.onClick(); }}>
              {it.icon && <i className={`fas ${it.icon}`} aria-hidden="true"></i>}{it.label}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}
