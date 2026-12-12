import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { Field, Notice, useAction, useLoad } from '../finance/shared';

/** SSNIT rates, PAYE bands and attendance rules. Managers only. Check the figures against current GRA and SSNIT notices. */
const PayrollSettings = ({ s, canEdit }) => {
  const { busy, message, run } = useAction();
  const [f, setF] = useState(null);
  useLoad(async () => {
    const { data, error } = await supabase.from('hotel_settings').select('value').eq('key', 'payroll_settings').maybeSingle();
    if (error) throw error;
    setF(data?.value || null);
    return data;
  }, []);
  if (!f) return <p className={s.muted}>Loading…</p>;
  const num = (k, label, step = '0.01') => (
    <Field s={s} label={label}><input type="number" step={step} min="0" disabled={!canEdit} className={s.input} value={f[k] ?? ''} onChange={(e) => setF({ ...f, [k]: e.target.value })} /></Field>
  );
  const setBand = (i, k, v) => setF({ ...f, paye_bands: f.paye_bands.map((b, j) => (j === i ? { ...b, [k]: v } : b)) });
  const save = () => run(async () => {
    const value = {
      ...f, ssnit_employee_pct: Number(f.ssnit_employee_pct), ssnit_employer_pct: Number(f.ssnit_employer_pct), standard_days: Number(f.standard_days),
      daily_hours: Number(f.daily_hours), late_grace_minutes: Number(f.late_grace_minutes) || 0, late_penalty: f.late_penalty !== false, overtime_multiplier: Number(f.overtime_multiplier),
      paye_bands: f.paye_bands.map((b) => ({ width: b.width === '' || b.width == null ? null : Number(b.width), rate: Number(b.rate) })),
    };
    if (value.paye_bands.some((b, i) => (b.width == null) !== (i === value.paye_bands.length - 1))) return { error: { message: 'Only the last band is open-ended (no width)' } };
    return supabase.from('hotel_settings').upsert({ key: 'payroll_settings', value }, { onConflict: 'key' });
  }, 'Saved. Applies to payrolls prepared from now on.');
  return (
    <div className="space-y-4">
      <Notice message={message} />
      <div className="grid gap-3 md:grid-cols-6">
        {num('ssnit_employee_pct', 'SSNIT employee %')}{num('ssnit_employer_pct', 'SSNIT employer %')}
        {num('standard_days', 'Pay days per month', '1')}{num('late_grace_minutes', 'Late grace (minutes)', '1')}{num('daily_hours', 'Hours per day', '0.5')}{num('overtime_multiplier', 'Overtime rate (x hourly)')}
      </div>
      <label className="flex items-center gap-2 text-sm"><input type="checkbox" disabled={!canEdit} checked={f.late_penalty !== false} onChange={(e) => setF({ ...f, late_penalty: e.target.checked })} /> Deduct pay for late arrival (minutes beyond the grace period, at the hourly rate)</label>
      <div>
        <div className="font-medium mb-2">PAYE bands (monthly taxable income)</div>
        <div className="space-y-2">
          {f.paye_bands.map((b, i) => (
            <div key={i} className="flex flex-wrap items-center gap-2 text-sm">
              <span className={`w-24 ${s.muted}`}>{i === 0 ? 'First' : i === f.paye_bands.length - 1 ? 'Exceeding' : 'Next'}</span>
              {b.width == null ? <span className="w-[140px]">the rest</span> : <input type="number" step="0.01" min="0" disabled={!canEdit} className={`${s.input} max-w-[140px]`} value={b.width} onChange={(e) => setBand(i, 'width', e.target.value)} />}
              <span>taxed at</span><input type="number" step="0.5" min="0" max="100" disabled={!canEdit} className={`${s.input} max-w-[100px]`} value={b.rate} onChange={(e) => setBand(i, 'rate', e.target.value)} /><span>%</span>
            </div>
          ))}
        </div>
      </div>
      <p className={`text-xs ${s.muted}`}>SSNIT is worked on basic salary earned. Taxable income = basic earned + taxable allowances + overtime + other earnings - employee SSNIT. Verify rates and bands against current GRA and SSNIT notices. Special overtime tax concessions are not applied.</p>
      {canEdit && <button type="button" className={s.primary} disabled={busy} onClick={save}>Save settings</button>}
    </div>
  );
};

export default PayrollSettings;
