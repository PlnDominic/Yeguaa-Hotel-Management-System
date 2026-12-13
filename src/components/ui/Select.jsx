import React, { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';

/**
 * Drop-in replacement for <select> (same <option>/<optgroup> children, value, onChange(e) with e.target.value/name,
 * disabled, required, name, id, className, aria-label) that opens an Apple-style popup menu with a red check on the
 * chosen row. Only the tag name changes in a form. Multi-selects stay native.
 */
const WRAPPER_TOKEN = /^((sm|md|lg|xl):)?(w-|max-w-|min-w-|flex-|basis-|grow|shrink|col-span|self-|m[trblxy]?-)/;

const text = (node) => React.Children.toArray(node).map((c) => (typeof c === 'string' || typeof c === 'number' ? String(c) : c?.props ? text(c.props.children) : '')).join('');

function collect(children, out = [], group = null) {
  React.Children.forEach(children, (child) => {
    if (!React.isValidElement(child)) return;
    if (child.type === 'optgroup') {
      out.push({ kind: 'group', label: child.props.label });
      collect(child.props.children, out, child.props.label);
    } else if (child.type === 'option') {
      const label = text(child.props.children);
      out.push({ kind: 'option', value: child.props.value !== undefined ? String(child.props.value) : label, label, disabled: !!child.props.disabled });
    } else if (child.props?.children) {
      collect(child.props.children, out, group);
    }
  });
  return out;
}

export default function Select({ value, defaultValue, onChange, name, id, className = '', disabled, required, children, multiple, ...rest }) {
  return <AppleSelect {...{ value, defaultValue, onChange, name, id, className, disabled, required, children, rest, multiple: !!multiple }} />;
}

function AppleSelect({ value, defaultValue, onChange, name, id, className, disabled, required, children, rest, multiple }) {
  const items = useMemo(() => collect(children), [children]);
  const options = items.filter((i) => i.kind === 'option');
  const [inner, setInner] = useState(defaultValue !== undefined ? (Array.isArray(defaultValue) ? defaultValue : String(defaultValue)) : null);
  const picked = multiple ? (Array.isArray(value) ? value : Array.isArray(inner) ? inner : []).map(String) : [];
  const current = multiple ? picked.join(',') : value !== undefined && value !== null ? String(value) : inner !== null ? inner : options[0]?.value ?? '';
  const selected = options.find((o) => o.value === current) || (value === undefined ? options[0] : null);
  const [open, setOpen] = useState(false);
  const [pos, setPos] = useState(null);
  const [hi, setHi] = useState(-1);
  const btn = useRef(null);
  const menu = useRef(null);

  const tokens = String(className).split(/\s+/).filter(Boolean);
  const wrap = tokens.filter((t) => WRAPPER_TOKEN.test(t));
  if (!wrap.some((t) => /(^|:)w-|max-w-/.test(t))) wrap.push('w-full');

  const place = () => {
    const r = btn.current?.getBoundingClientRect();
    if (!r) return;
    const room = window.innerHeight - r.bottom;
    const up = room < 260 && r.top > room;
    setPos({ left: r.left, width: Math.max(r.width, 160), top: up ? undefined : r.bottom + 6, bottom: up ? window.innerHeight - r.top + 6 : undefined, maxHeight: Math.max(160, Math.min(320, (up ? r.top : room) - 16)) });
  };
  useLayoutEffect(() => { if (open) place(); }, [open]);
  useEffect(() => {
    if (!open) return undefined;
    const away = (e) => { if (!btn.current?.contains(e.target) && !menu.current?.contains(e.target)) setOpen(false); };
    const close = (e) => { if (!menu.current?.contains(e.target)) setOpen(false); };
    document.addEventListener('mousedown', away);
    window.addEventListener('resize', close);
    window.addEventListener('scroll', close, true);
    return () => { document.removeEventListener('mousedown', away); window.removeEventListener('resize', close); window.removeEventListener('scroll', close, true); };
  }, [open]);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  useEffect(() => { if (open) { setHi(options.findIndex((o) => o.value === current)); } }, [open]);
  useEffect(() => { menu.current?.querySelector('[data-hi="true"]')?.scrollIntoView({ block: 'nearest' }); }, [hi, open]);

  const choose = (o) => {
    if (o.disabled) return;
    if (multiple) {
      const next = picked.includes(o.value) ? picked.filter((v) => v !== o.value) : [...picked, o.value];
      setInner(next);
      const target = { value: next, name, id, type: 'select-multiple', selectedOptions: next.map((v) => ({ value: v })) };
      onChange?.({ target, currentTarget: target, preventDefault() {}, stopPropagation() {}, persist() {} });
      return;
    }
    setInner(o.value);
    setOpen(false);
    const target = { value: o.value, name, id, type: 'select-one' };
    onChange?.({ target, currentTarget: target, preventDefault() {}, stopPropagation() {}, persist() {} });
    btn.current?.focus();
  };
  const onKey = (e) => {
    if (disabled) return;
    const step = (d) => { let i = hi; for (let n = 0; n < options.length; n += 1) { i = (i + d + options.length) % options.length; if (!options[i].disabled) break; } setHi(i); };
    if (!open && ['ArrowDown', 'ArrowUp', 'Enter', ' '].includes(e.key)) { e.preventDefault(); setOpen(true); return; }
    if (!open) return;
    if (e.key === 'ArrowDown') { e.preventDefault(); step(1); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); step(-1); }
    else if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); if (options[hi]) choose(options[hi]); }
    else if (e.key === 'Escape' || e.key === 'Tab') { setOpen(false); }
  };

  let optIndex = -1;
  return (
    <div className={`am-select ${wrap.join(' ')}`}>
      <button
        type="button" ref={btn} id={id} name={name} disabled={disabled}
        className={`am-select-btn ${tokens.filter((t) => !WRAPPER_TOKEN.test(t)).join(' ')}`}
        aria-haspopup="listbox" aria-expanded={open} aria-label={rest['aria-label']} title={rest.title}
        onClick={() => !disabled && setOpen((o) => !o)} onKeyDown={onKey}
      >
        <span className={`am-select-label${multiple ? (picked.length ? '' : ' is-placeholder') : selected && selected.value !== '' ? '' : ' is-placeholder'}`}>{multiple ? (picked.length ? options.filter((o) => picked.includes(o.value)).map((o) => o.label).join(', ') : 'Choose…') : selected ? selected.label : ''}</span>
      </button>
      {required && !multiple && <input tabIndex={-1} aria-hidden="true" className="am-select-req" value={current} required onChange={() => {}} />}
      {open && pos && createPortal(
        <div ref={menu} role="listbox" aria-multiselectable={multiple || undefined} className="am-select-menu am-popover" style={{ position: 'fixed', zIndex: 10060, left: pos.left, minWidth: Math.min(pos.width, 130), top: pos.top, bottom: pos.bottom, maxHeight: pos.maxHeight }}>
          {items.map((it, k) => {
            if (it.kind === 'group') return <div key={`g${k}`} className="am-select-group">{it.label}</div>;
            optIndex += 1;
            const idx = optIndex;
            const on = multiple ? picked.includes(it.value) : it.value === current;
            return (
              <div key={`o${k}`} role="option" aria-selected={on} aria-disabled={it.disabled} data-hi={idx === hi} className={`am-select-opt${on ? ' is-on' : ''}${idx === hi ? ' is-hi' : ''}${it.disabled ? ' is-off' : ''}`}
                onMouseEnter={() => setHi(idx)} onMouseDown={(e) => e.preventDefault()} onClick={() => choose(it)}>
                <span className="am-select-check">{on ? '✓' : ''}</span>
                <span>{it.label || ' '}</span>
              </div>
            );
          })}
        </div>, document.body)}
    </div>
  );
}
