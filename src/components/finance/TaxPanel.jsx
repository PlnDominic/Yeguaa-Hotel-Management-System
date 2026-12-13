import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { DEFAULT_COMPONENTS, DEFAULT_DEPARTMENTS, round2 } from '../../utils/tax';
import { Field, Grid, Notice, money, monthStart, today, useAction, useLoad } from './shared';
import { DateField } from '../ui/DateField';

const DEPARTMENTS = [['rooms', 'Rooms'], ['restaurant', 'Restaurant'], ['bar', 'Bar'], ['pool', 'Pool'], ['services', 'Other services']];

/** Tax rates (managers edit) and what is owed to each authority for a period (managers and accountants read). */
const TaxPanel = ({ s }) => {
  const { busy, message, run } = useAction();
  const [from, setFrom] = useState(monthStart());
  const [to, setTo] = useState(today());
  const [settings, reload] = useLoad(async () => {
    const { data, error } = await supabase.from('hotel_settings').select('key, value').in('key', ['tax_components', 'tax_departments']);
    if (error) throw error;
    const by = Object.fromEntries((data || []).map((r) => [r.key, r.value]));
    return { components: by.tax_components || DEFAULT_COMPONENTS, departments: by.tax_departments || DEFAULT_DEPARTMENTS };
  }, []);
  const [owed, , owedError] = useLoad(async () => {
    const { data, error } = await supabase.rpc('tax_remittance', { p_from: from, p_to: to });
    if (error) throw error;
    return data || [];
  }, [from, to]);
  const [draft, setDraft] = useState(null);

  const current = draft || settings;
  const sum = current ? round2(current.components.reduce((t, c) => t + (Number(c.rate) || 0), 0)) : 0;
  const totalOwed = round2((owed || []).reduce((t, r) => t + Number(r.collected || 0), 0));

  const edit = (patch) => setDraft({ ...current, ...patch });
  const setRate = (code, rate) => edit({ components: current.components.map((c) => (c.code === code ? { ...c, rate } : c)) });
  const save = (e) => {
    e.preventDefault();
    const components = current.components.map((c) => ({ ...c, rate: Number(c.rate) }));
    run(async () => {
      for (const [key, value] of [['tax_components', components], ['tax_departments', current.departments]]) {
        const { error } = await supabase.from('hotel_settings').upsert({ key, value }, { onConflict: 'key' });
        if (error) return { error };
      }
      setDraft(null); await reload();
      return {};
    }, 'Tax settings saved. New receipts use them; receipts already posted are not changed.');
  };

  return (
    <div className="space-y-4">
      <Notice message={message} />
      {owedError && <Notice message={{ ok: false, text: owedError }} />}

      <div className="flex flex-wrap items-end gap-3">
        <Field s={s} label="From"><DateField className={s.input} value={from} onChange={(e) => setFrom(e.target.value)} /></Field>
        <Field s={s} label="To"><DateField className={s.input} value={to} onChange={(e) => setTo(e.target.value)} /></Field>
      </div>
      <Grid s={s} head={['Payable to', 'Account', 'Amount owed']}
        rows={[...(owed || []).filter((r) => r.account_code !== '2100' || Number(r.collected) !== 0).map((r) => [r.account_name.replace(/ payable$/i, ''), r.account_code, money(r.collected)]),
          [<strong key="t">Total collected</strong>, '', <strong key="v">{money(totalOwed)}</strong>]]} />
      <p className={`text-xs ${s.muted}`}>Collected on tax-inclusive sales for the dates above, less refunds. Account 2100 only appears if it holds older, unsplit tax.</p>

      {current && (
        <form onSubmit={save} className={`space-y-4 rounded-xl border p-4 ${s.card}`}>
          <h3 className="font-semibold">Rates (prices include these)</h3>
          <div className="grid gap-3 md:grid-cols-4">
            {current.components.map((c) => (
              <Field key={c.code} s={s} label={`${c.name} %`}>
                <input type="number" step="0.01" min="0" max="50" className={s.input} value={c.rate} disabled={!s.isManager}
                  onChange={(e) => setRate(c.code, e.target.value)} required />
              </Field>
            ))}
          </div>
          <p className="text-sm">Total on a price: <strong>{sum}%</strong>. A GH₵ {money(100 * (1 + sum / 100)).replace('GH₵', '')} price splits into GH₵ 100.00 net and GH₵ {(sum).toFixed(2)} of tax.</p>
          <div>
            <h4 className={`mb-2 text-sm ${s.muted}`}>Charged on</h4>
            <div className="flex flex-wrap gap-4">
              {DEPARTMENTS.map(([key, label]) => (
                <label key={key} className="flex items-center gap-2 text-sm">
                  <input type="checkbox" disabled={!s.isManager} checked={Boolean(current.departments[key])}
                    onChange={(e) => edit({ departments: { ...current.departments, [key]: e.target.checked } })} />{label}
                </label>
              ))}
            </div>
          </div>
          {s.isManager ? (
            <div className="flex gap-2">
              <button type="submit" className={s.primary} disabled={busy || !draft}>Save rates</button>
              {draft && <button type="button" className={s.ghost} onClick={() => setDraft(null)}>Discard</button>}
            </div>
          ) : <p className={`text-xs ${s.muted}`}>Only managers can change rates.</p>}
        </form>
      )}
    </div>
  );
};

export default TaxPanel;
