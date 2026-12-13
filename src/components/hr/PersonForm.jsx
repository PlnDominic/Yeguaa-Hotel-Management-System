import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { Field } from '../finance/shared';

/** One staff member's private HR record: Ghana Card, SSNIT, emergency contact and pay. Shown inside the staff member's own form on the Staff page. */
const CARD = /^GHA-[0-9]{9}-[0-9]$/;
const BUCKET = 'staff-documents';

/** One private document: shows whether an image is on file, opens it through a short-lived link, replaces it. */
const DocSlot = ({ s, label, path, staffId, kind, onSaved, disabled }) => {
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const view = async () => {
    const { data, error } = await supabase.storage.from(BUCKET).createSignedUrl(path, 60);
    if (error) { setErr(error.message); return; }
    window.open(data.signedUrl, '_blank', 'noopener');
  };
  const upload = async (file) => {
    if (!file) return;
    if (!/^image\/|application\/pdf/.test(file.type)) { setErr('Choose a photo or PDF'); return; }
    if (file.size > 5 * 1024 * 1024) { setErr('The file must be under 5 MB'); return; }
    setBusy(true); setErr('');
    const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '');
    const target = `${staffId}/${kind}-${Date.now()}.${ext}`;
    const { error } = await supabase.storage.from(BUCKET).upload(target, file, { upsert: false });
    setBusy(false);
    if (error) { setErr(error.message); return; }
    onSaved(target);
  };
  return (
    <div className="text-sm">
      <div className={s.muted}>{label}</div>
      <div className="mt-1 flex flex-wrap items-center gap-2">
        {path ? <button type="button" className="text-blue-600 hover:underline" onClick={view}>View on file</button> : <span className="text-amber-600">Not uploaded</span>}
        {!staffId && <span className={s.muted}>Save the staff member first, then attach the photo.</span>}
        {!disabled && <input type="file" accept="image/*,application/pdf" disabled={busy} onChange={(e) => upload(e.target.files?.[0])} className="text-xs" />}
      </div>
      {err && <div className="text-xs text-red-600 mt-1">{err}</div>}
    </div>
  );
};

/** The HR fields (Ghana Card, SSNIT, emergency contact, pay). `f` is the form state, `set(key, value)` changes it, `staffId` is null until the person is saved. */
export const HrFields = ({ s, f, set, canEdit, staffId }) => {
  const text = (k, label, props = {}) => (
    <Field s={s} label={label}><input className={s.input} value={f[k] ?? ''} disabled={!canEdit} onChange={(e) => set(k, e.target.value)} {...props} /></Field>
  );
  const setAllowance = (i, k, v) => set('allowances', f.allowances.map((a, j) => (j === i ? { ...a, [k]: v } : a)));
  return (
    <div className="space-y-4">
      <div className="grid gap-3 md:grid-cols-3">
        {text('ghana_card_no', 'Ghana Card number', { placeholder: 'GHA-123456789-0' })}
        {text('ssnit_no', 'SSNIT number')}
        {text('tin_no', 'TIN (GRA)')}
        <DocSlot s={s} label="Ghana Card - front" path={f.ghana_card_front} staffId={staffId} kind="card-front" disabled={!canEdit || !staffId} onSaved={(p) => set('ghana_card_front', p)} />
        <DocSlot s={s} label="Ghana Card - back" path={f.ghana_card_back} staffId={staffId} kind="card-back" disabled={!canEdit || !staffId} onSaved={(p) => set('ghana_card_back', p)} />
      </div>
      <div>
        <div className="font-medium mb-2">Emergency contact</div>
        <div className="grid gap-3 md:grid-cols-3">
          {text('emergency_name', 'Name')}{text('emergency_phone', 'Phone')}{text('emergency_relationship', 'Relationship')}
          {text('emergency_card_no', 'Their Ghana Card number', { placeholder: 'GHA-123456789-0' })}
          <DocSlot s={s} label="Their Ghana Card - front" path={f.emergency_card_front} staffId={staffId} kind="emergency-front" disabled={!canEdit || !staffId} onSaved={(p) => set('emergency_card_front', p)} />
          <DocSlot s={s} label="Their Ghana Card - back" path={f.emergency_card_back} staffId={staffId} kind="emergency-back" disabled={!canEdit || !staffId} onSaved={(p) => set('emergency_card_back', p)} />
        </div>
      </div>
      <div>
        <div className="font-medium mb-2">Pay</div>
        <div className="grid gap-3 md:grid-cols-4">
          {text('basic_salary', 'Basic salary per month (GH₵)', { type: 'number', min: 0, step: '0.01' })}
          {text('bank_name', 'Bank')}{text('bank_account', 'Account number')}
          <div className="text-sm space-y-1 pt-5">
            <label className="flex items-center gap-2"><input type="checkbox" disabled={!canEdit} checked={f.ssnit_applies !== false} onChange={(e) => set('ssnit_applies', e.target.checked)} /> SSNIT applies</label>
            <label className="flex items-center gap-2"><input type="checkbox" disabled={!canEdit} checked={f.paye_applies !== false} onChange={(e) => set('paye_applies', e.target.checked)} /> PAYE applies</label>
          </div>
        </div>
        <div className="mt-3 space-y-2">
          <div className={`text-sm ${s.muted}`}>Monthly allowances</div>
          {f.allowances.map((a, i) => (
            <div key={i} className="flex flex-wrap items-center gap-2">
              <input className={`${s.input} max-w-[200px]`} placeholder="Name" disabled={!canEdit} value={a.name || ''} onChange={(e) => setAllowance(i, 'name', e.target.value)} />
              <input className={`${s.input} max-w-[140px]`} type="number" min="0" step="0.01" placeholder="Amount" disabled={!canEdit} value={a.amount ?? ''} onChange={(e) => setAllowance(i, 'amount', e.target.value)} />
              <label className="text-sm flex items-center gap-1"><input type="checkbox" disabled={!canEdit} checked={a.taxable !== false} onChange={(e) => setAllowance(i, 'taxable', e.target.checked)} /> Taxable</label>
              {canEdit && <button type="button" className="text-red-600 text-sm" onClick={() => set('allowances', f.allowances.filter((_, j) => j !== i))}>Remove</button>}
            </div>
          ))}
          {canEdit && <button type="button" className={s.ghost} onClick={() => set('allowances', [...f.allowances, { name: '', amount: '', taxable: true }])}>Add allowance</button>}
        </div>
      </div>
    </div>
  );
};

/** The row to save from the HR form state; throws an Error with a plain message when a Ghana Card number is malformed. */
export const buildHrRow = (f) => {
  if (f.ghana_card_no && !CARD.test(f.ghana_card_no.trim().toUpperCase())) throw new Error('Ghana Card number looks like GHA-123456789-0');
  if (f.emergency_card_no && !CARD.test(f.emergency_card_no.trim().toUpperCase())) throw new Error("The emergency contact's Ghana Card number looks like GHA-123456789-0");
  return {
    ghana_card_no: f.ghana_card_no?.trim().toUpperCase() || null, ghana_card_front: f.ghana_card_front || null, ghana_card_back: f.ghana_card_back || null,
    ssnit_no: f.ssnit_no?.trim() || null, tin_no: f.tin_no?.trim() || null,
    emergency_name: f.emergency_name?.trim() || null, emergency_phone: f.emergency_phone?.trim() || null, emergency_relationship: f.emergency_relationship?.trim() || null,
    emergency_card_no: f.emergency_card_no?.trim().toUpperCase() || null, emergency_card_front: f.emergency_card_front || null, emergency_card_back: f.emergency_card_back || null,
    basic_salary: Number(f.basic_salary) || 0,
    allowances: (f.allowances || []).filter((a) => a.name?.trim() && Number(a.amount) > 0).map((a) => ({ name: a.name.trim(), amount: Number(a.amount), taxable: a.taxable !== false })),
    ssnit_applies: f.ssnit_applies !== false, paye_applies: f.paye_applies !== false, bank_name: f.bank_name?.trim() || null, bank_account: f.bank_account?.trim() || null,
  };
};

/** What is still missing from a person's HR record, for the Staff directory. */
export const hrGaps = (h = {}) => [!h.ghana_card_no && 'Ghana Card no.', !(h.ghana_card_front && h.ghana_card_back) && 'Card images', !h.ssnit_no && 'SSNIT',
  !h.emergency_name && 'Emergency contact', !(h.basic_salary > 0) && 'Salary'].filter(Boolean);

